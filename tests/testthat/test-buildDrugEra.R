# Runs buildDrugEra() (inst/sql/sql_server/OMOP_CDM_drug_era.sql, shown on the
# "SQL Scripts" page of the website) against a SQLite CDM and checks the
# resulting eras. Scenarios taken from
# https://github.com/OHDSI/CommonDataModel/issues/761

skip_if_not_installed("RSQLite")

# Day 1 of the scenarios below is 2020-01-01
scenarioDay <- function(day) {
  as.Date("2020-01-01") + (day - 1)
}

# Date literal in the yyyymmdd form that SqlRender translates for every dialect
dateLiteral <- function(date) {
  paste0("CAST('", format(date, "%Y%m%d"), "' AS DATE)")
}

# The DRUG_EXPOSURE table is the same in the supported CDM versions, so the
# scenarios run on the latest version only
latestCdmVersion <- tail(listSupportedVersions(), 1)

# Create an empty CDM in a new SQLite database and load one ingredient, one
# drug mapped to it and the drug exposures. `exposures` is a data frame with
# columns `person_id`, `start_day` and `end_day` (inclusive, see scenarioDay).
# Returns the connection details of the database.
createDrugEraTestCdm <- function(exposures, cdmVersion = latestCdmVersion, envir = parent.frame()) {
  dbFile <- withr::local_tempfile(fileext = ".sqlite", .local_envir = envir)
  connectionDetails <- DatabaseConnector::createConnectionDetails(dbms = "sqlite", server = dbFile)

  con <- DatabaseConnector::connect(connectionDetails)
  on.exit(DatabaseConnector::disconnect(con))
  executeOhdsiSql <- function(sql, ...) {
    sql <- SqlRender::translate(SqlRender::render(sql, ...), targetDialect = "sqlite")
    DatabaseConnector::executeSql(con, sql, progressBar = FALSE, reportOverallTime = FALSE)
  }

  executeOhdsiSql(createDdl(cdmVersion), cdmDatabaseSchema = "main")

  executeOhdsiSql(
    "INSERT INTO @cdm_schema.concept
       (concept_id, concept_name, domain_id, vocabulary_id, concept_class_id,
        standard_concept, concept_code, valid_start_date, valid_end_date)
     VALUES
       (1, 'test ingredient', 'Drug', 'RxNorm', 'Ingredient', 'S', 'ING',
        CAST('19700101' AS DATE), CAST('20991231' AS DATE)),
       (2, 'test clinical drug', 'Drug', 'RxNorm', 'Clinical Drug', 'S', 'DRUG',
        CAST('19700101' AS DATE), CAST('20991231' AS DATE));
     INSERT INTO @cdm_schema.concept_ancestor
       (ancestor_concept_id, descendant_concept_id,
        min_levels_of_separation, max_levels_of_separation)
     VALUES (1, 1, 0, 0), (1, 2, 1, 1);",
    cdm_schema = "main"
  )

  for (i in seq_len(nrow(exposures))) {
    executeOhdsiSql(
      "INSERT INTO @cdm_schema.drug_exposure
         (drug_exposure_id, person_id, drug_concept_id,
          drug_exposure_start_date, drug_exposure_end_date, drug_type_concept_id)
       VALUES (@id, @person_id, 2, @start_date, @end_date, 0);",
      cdm_schema = "main",
      id = i,
      person_id = exposures$person_id[i],
      start_date = dateLiteral(scenarioDay(exposures$start_day[i])),
      end_date = dateLiteral(scenarioDay(exposures$end_day[i]))
    )
  }

  return(connectionDetails)
}

getDrugEras <- function(connectionDetails) {
  con <- DatabaseConnector::connect(connectionDetails)
  on.exit(DatabaseConnector::disconnect(con))
  eras <- DatabaseConnector::querySql(
    con,
    "SELECT person_id, drug_concept_id, drug_era_start_date, drug_era_end_date,
            drug_exposure_count, gap_days
     FROM main.drug_era
     ORDER BY person_id, drug_era_start_date",
    snakeCaseToCamelCase = TRUE
  )
  return(eras)
}

for (cdmVersion in listSupportedVersions()) {
  test_that(paste("buildDrugEra builds an era from a single exposure, CDM", cdmVersion), {
    exposures <- data.frame(
      person_id = 1,
      start_day = 1,
      end_day = 5
    )
    connectionDetails <- createDrugEraTestCdm(exposures, cdmVersion = cdmVersion)

    buildDrugEra(connectionDetails, cdmDatabaseSchema = "main")
    eras <- getDrugEras(connectionDetails)

    expect_equal(nrow(eras), 1)
    expect_equal(eras$personId, 1)
    expect_equal(eras$drugConceptId, 1)
    expect_equal(eras$drugEraStartDate, scenarioDay(1))
    expect_equal(eras$drugEraEndDate, scenarioDay(5))
    expect_equal(eras$drugExposureCount, 1)
  })
}

test_that("buildDrugEra collapses overlapping exposures", {
  # day:        1  2  3  4  5  6  7
  # exposure 1: |-----------|
  # exposure 2:       |-----------|
  exposures <- data.frame(
    person_id = 1,
    start_day = c(1, 3),
    end_day = c(5, 7)
  )
  connectionDetails <- createDrugEraTestCdm(exposures)

  buildDrugEra(connectionDetails, cdmDatabaseSchema = "main")
  eras <- getDrugEras(connectionDetails)

  expect_equal(nrow(eras), 1)
  expect_equal(eras$personId, 1)
  expect_equal(eras$drugConceptId, 1)
  expect_equal(eras$drugEraStartDate, scenarioDay(1))
  expect_equal(eras$drugEraEndDate, scenarioDay(7))
  expect_equal(eras$drugExposureCount, 2)
})

test_that("buildDrugEra collapses overlapping and nearby exposures", {
  # day:        1  2  3  4  5  6  7  8  9 10 11 12 13 14 15 16 17 18 19 20
  # exposure 1: |-----------|
  # exposure 2:       |-----------|
  # exposure 3:                               |-----|
  # exposure 4:                                              |-----------|
  exposures <- data.frame(
    person_id = 1,
    start_day = c(1, 3, 11, 16),
    end_day = c(5, 7, 13, 20)
  )
  connectionDetails <- createDrugEraTestCdm(exposures)

  buildDrugEra(connectionDetails, cdmDatabaseSchema = "main")
  eras <- getDrugEras(connectionDetails)

  expect_equal(nrow(eras), 1)
  expect_equal(eras$personId, 1)
  expect_equal(eras$drugConceptId, 1)
  expect_equal(eras$drugEraStartDate, scenarioDay(1))
  expect_equal(eras$drugEraEndDate, scenarioDay(20))
  expect_equal(eras$drugExposureCount, 4)
})

test_that("buildDrugEra joins consecutive exposures", {
  # day:        1  2  3  4  5  6  7  8  9 10
  # exposure 1: |-----------|
  # exposure 2:                |-----------|
  exposures <- data.frame(
    person_id = 1,
    start_day = c(1, 6),
    end_day = c(5, 10)
  )
  connectionDetails <- createDrugEraTestCdm(exposures)

  buildDrugEra(connectionDetails, cdmDatabaseSchema = "main")
  eras <- getDrugEras(connectionDetails)

  expect_equal(nrow(eras), 1)
  expect_equal(eras$drugEraStartDate, scenarioDay(1))
  expect_equal(eras$drugEraEndDate, scenarioDay(10))
  expect_equal(eras$drugExposureCount, 2)
})

test_that("buildDrugEra starts a new era after more than 30 days", {
  # day:        1  2  3  4  5  ... 40 41 42 43 44 45
  # exposure 1: |-----------|  ...
  # exposure 2:                ... |---------------|
  exposures <- data.frame(
    person_id = 1,
    start_day = c(1, 40),
    end_day = c(5, 45)
  )
  connectionDetails <- createDrugEraTestCdm(exposures)

  buildDrugEra(connectionDetails, cdmDatabaseSchema = "main")
  eras <- getDrugEras(connectionDetails)

  expect_equal(nrow(eras), 2)
  expect_equal(eras$personId, c(1, 1))
  expect_equal(eras$drugEraStartDate, scenarioDay(c(1, 40)))
  expect_equal(eras$drugEraEndDate, scenarioDay(c(5, 45)))
  expect_equal(eras$drugExposureCount, c(1, 1))
})

test_that("buildDrugEra keeps the exposures of different persons apart", {
  # day:        1  2  3  4  5  6  7
  # person 1:   |-----------|
  # person 2:         |-----------|
  exposures <- data.frame(
    person_id = c(1, 2),
    start_day = c(1, 3),
    end_day = c(5, 7)
  )
  connectionDetails <- createDrugEraTestCdm(exposures)

  buildDrugEra(connectionDetails, cdmDatabaseSchema = "main")
  eras <- getDrugEras(connectionDetails)

  expect_equal(nrow(eras), 2)
  expect_equal(eras$personId, c(1, 2))
  expect_equal(eras$drugEraStartDate, scenarioDay(c(1, 3)))
  expect_equal(eras$drugEraEndDate, scenarioDay(c(5, 7)))
  expect_equal(eras$drugExposureCount, c(1, 1))
})

test_that("buildDrugEra warns when DRUG_ERA already has rows", {
  exposures <- data.frame(
    person_id = 1,
    start_day = 1,
    end_day = 5
  )
  connectionDetails <- createDrugEraTestCdm(exposures)

  expect_no_warning(buildDrugEra(connectionDetails, cdmDatabaseSchema = "main"))
  expect_warning(
    buildDrugEra(connectionDetails, cdmDatabaseSchema = "main"),
    "already has rows"
  )
  eras <- getDrugEras(connectionDetails)

  # the second run adds its eras to the ones from the first run
  expect_equal(nrow(eras), 2)
})

test_that("buildDrugEra empties DRUG_ERA first when truncate = TRUE", {
  exposures <- data.frame(
    person_id = 1,
    start_day = 1,
    end_day = 5
  )
  connectionDetails <- createDrugEraTestCdm(exposures)

  buildDrugEra(connectionDetails, cdmDatabaseSchema = "main")
  expect_no_warning(buildDrugEra(connectionDetails, cdmDatabaseSchema = "main", truncate = TRUE))
  eras <- getDrugEras(connectionDetails)

  expect_equal(nrow(eras), 1)
  expect_equal(eras$drugEraStartDate, scenarioDay(1))
  expect_equal(eras$drugEraEndDate, scenarioDay(5))
})
