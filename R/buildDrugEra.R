#' Build the DRUG_ERA table from the DRUG_EXPOSURE table
#'
#' Runs the drug era script that is shown on the "SQL Scripts" page of the CDM website
#' (\code{inst/sql/sql_server/OMOP_CDM_drug_era.sql}) on a database. The script strings together the
#' periods of time that a person is exposed to an active drug ingredient, allowing for gaps of up to 30
#' days, and inserts the resulting eras into the DRUG_ERA table.
#'
#' @details
#' The script reads DRUG_EXPOSURE, CONCEPT and CONCEPT_ANCESTOR (RxNorm ingredients) from the CDM schema and
#' inserts into DRUG_ERA. It doesn't delete existing rows itself, so if DRUG_ERA already has rows
#' \code{buildDrugEra()} gives a warning and the new eras are added to them, unless \code{truncate = TRUE},
#' which empties DRUG_ERA first. The script uses a temp table, so on dialects that emulate temp tables (for
#' example Oracle, BigQuery, Spark and Snowflake) \code{tempEmulationSchema} has to be set.
#'
#' @param connectionDetails An object of class connectionDetails as created by the DatabaseConnector::createConnectionDetails function.
#' @param cdmDatabaseSchema The schema of the CDM instance that holds the DRUG_EXPOSURE, CONCEPT, CONCEPT_ANCESTOR and DRUG_ERA tables. For example, this would be "ohdsi.dbo" when testing on sql server.
#' @param tempEmulationSchema The schema used to emulate temp tables on dialects that do not support them, see SqlRender::translate.
#' @param truncate Should DRUG_ERA be emptied before the script runs? TRUE or FALSE. With FALSE, a warning is given if DRUG_ERA already has rows.
#' @param ... Other arguments passed on to DatabaseConnector::executeSql, for example progressBar, reportOverallTime or errorReportFile.
#' @return Called for its side effect of populating the DRUG_ERA table; returns NULL invisibly.
#' @export
#'
#' @examples
#' \dontrun{
#' buildDrugEra(connectionDetails = connectionDetails,
#'              cdmDatabaseSchema = "myCdm")
#'
#' # Rebuild DRUG_ERA from scratch
#' buildDrugEra(connectionDetails = connectionDetails,
#'              cdmDatabaseSchema = "myCdm",
#'              truncate = TRUE)
#'}
buildDrugEra <- function(connectionDetails,
                         cdmDatabaseSchema,
                         tempEmulationSchema = getOption("sqlRenderTempEmulationSchema"),
                         truncate = FALSE,
                         ...) {

  sqlFile <- system.file("sql", "sql_server", "OMOP_CDM_drug_era.sql",
                         package = "CommonDataModel", mustWork = TRUE)

  sql <- SqlRender::render(SqlRender::readSql(sqlFile), cdm_schema = cdmDatabaseSchema)
  sql <- SqlRender::translate(sql,
                              targetDialect = connectionDetails$dbms,
                              tempEmulationSchema = tempEmulationSchema)

  con <- DatabaseConnector::connect(connectionDetails = connectionDetails)
  on.exit(DatabaseConnector::disconnect(con))

  if (truncate) {
    DatabaseConnector::renderTranslateExecuteSql(con,
                                                 sql = "TRUNCATE TABLE @cdm_schema.drug_era;",
                                                 cdm_schema = cdmDatabaseSchema,
                                                 reportOverallTime = FALSE,
                                                 progressBar = FALSE)
  } else {
    existingEra <- DatabaseConnector::renderTranslateQuerySql(con,
                                                              sql = "SELECT TOP 1 drug_era_id FROM @cdm_schema.drug_era;",
                                                              cdm_schema = cdmDatabaseSchema)
    if (nrow(existingEra) > 0) {
      warning("DRUG_ERA in ", cdmDatabaseSchema, " already has rows, the new eras are added to them. ",
              "Use truncate = TRUE to empty DRUG_ERA first.", call. = FALSE)
    }
  }

  DatabaseConnector::executeSql(con, sql = sql, ...)

  invisible(NULL)
}
