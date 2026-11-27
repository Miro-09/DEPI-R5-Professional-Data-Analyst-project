-- Cell 14: Verify project acceptance criteria
-- Run in HospitalPatientRecords after Cell 13. No edits. Results show Check, Expected, Actual and PASS or FAIL.
-- A separate SSMS query tab is fine. Execute the entire cell, including any GO lines.

USE HospitalPatientRecords;
GO

-- Exact comparisons for counts, monetary cents, displayed percentages and ISO dates.
-- Coverage is rounded to two percentage points after dividing totals. Log/OLS/Spearman
-- calculations use float; practical comparison tolerances are documented below.
SET NOCOUNT ON;
DECLARE @actual table (CheckId int IDENTITY PRIMARY KEY,CheckName nvarchar(150),
                       Expected nvarchar(100),Actual nvarchar(100));
DECLARE @run bigint=(SELECT RunId FROM audit.LatestPublication);
DECLARE @count bigint,@pcount bigint,@timing bigint;
SELECT @count=COUNT_BIG(*) FROM clean.encounters;
SELECT @pcount=COUNT_BIG(*) FROM clean.procedures;
SELECT @timing=ProceduresOutsideEncounter FROM audit.ProcedureTimingReport;
INSERT @actual (CheckName,Expected,Actual) VALUES
(N'Patients',CONVERT(nvarchar(100),N'974'),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM clean.patients))),
(N'Encounters',CONVERT(nvarchar(100),N'27891'),CONVERT(nvarchar(100),@count)),
(N'Procedures',CONVERT(nvarchar(100),N'47701'),CONVERT(nvarchar(100),@pcount)),
(N'Payers',CONVERT(nvarchar(100),N'10'),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM clean.payers))),
(N'Organizations',CONVERT(nvarchar(100),N'1'),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM clean.organizations))),
(N'Distinct patients in encounters',CONVERT(nvarchar(100),N'974'),CONVERT(nvarchar(100),(SELECT UniquePatients FROM report.ProjectKpis))),
(N'Total claim cost',CONVERT(nvarchar(100),N'101514375.52'),CONVERT(nvarchar(100),(SELECT CONVERT(decimal(21,2),TotalClaimCost) FROM report.ProjectKpis))),
(N'Total payer coverage',CONVERT(nvarchar(100),N'31097506.99'),CONVERT(nvarchar(100),(SELECT CONVERT(decimal(21,2),TotalPayerCoverage) FROM report.ProjectKpis))),
(N'Total patient pays',CONVERT(nvarchar(100),N'70416868.53'),CONVERT(nvarchar(100),(SELECT CONVERT(decimal(21,2),TotalPatientPays) FROM report.ProjectKpis))),
(N'Median claim cost',CONVERT(nvarchar(100),N'278.58'),CONVERT(nvarchar(100),(SELECT CONVERT(decimal(21,2),MedianClaimCost) FROM report.ProjectKpis))),
(N'Overall coverage rate, rounded',CONVERT(nvarchar(100),N'30.63%'),CONVERT(nvarchar(100),(SELECT CONCAT(CONVERT(decimal(7,2),100.0*OverallCoverageRate),N'%') FROM report.ProjectKpis))),
(N'Zero-cost encounters with null coverage rate',CONVERT(nvarchar(100),N'89'),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM clean.encounters WHERE TOTAL_CLAIM_COST=0 AND COVERAGE_RATE IS NULL))),
(N'Encounters after recorded death',CONVERT(nvarchar(100),N'68'),CONVERT(nvarchar(100),(SELECT EncountersAfterDeath FROM audit.AfterDeathSummary))),
(N'Procedures starting before their encounter',CONVERT(nvarchar(100),N'2060'),CONVERT(nvarchar(100),(SELECT ProceduresBeforeEncounter FROM audit.ProcedureTimingReport))),
(N'Procedures ending after their encounter',CONVERT(nvarchar(100),N'26790'),CONVERT(nvarchar(100),(SELECT ProceduresAfterEncounter FROM audit.ProcedureTimingReport))),
(N'Procedures outside their encounter, counted once each',CONVERT(nvarchar(100),N'28849'),CONVERT(nvarchar(100),@timing)),
(N'Encounter cost outliers',CONVERT(nvarchar(100),N'1184'),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM clean.encounters WHERE FLAG_COST_OUTLIER=1))),
(N'Procedure cost outliers',CONVERT(nvarchar(100),N'0'),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM clean.procedures WHERE FLAG_COST_OUTLIER=1))),
(N'Extreme encounter durations',CONVERT(nvarchar(100),N'9'),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM clean.encounters WHERE FLAG_EXTREME_DURATION=1))),
(N'Mandatory validation failures',CONVERT(nvarchar(100),N'0'),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM audit.CheckResult WHERE RunId=@run AND Phase='Final' AND IssueCount>0))),
(N'Final data quality status',CONVERT(nvarchar(100),N'PASSED WITH WARNINGS'),CONVERT(nvarchar(100),(SELECT [Status] FROM audit.LatestPublication)));

-- Check calendar boundaries, continuity, primary/foreign keys and joins.
INSERT @actual (CheckName,Expected,Actual) VALUES
(N'Calendar first date',CONVERT(nvarchar(100),N'2011-01-02'),CONVERT(nvarchar(100),(SELECT CONVERT(nvarchar(10),MIN([Date]),23) FROM clean.Calendar))),
(N'Calendar last date',CONVERT(nvarchar(100),N'2022-02-05'),CONVERT(nvarchar(100),(SELECT CONVERT(nvarchar(10),MAX([Date]),23) FROM clean.Calendar))),
(N'Calendar total dates',CONVERT(nvarchar(100),N'4053'),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM clean.Calendar))),
(N'Calendar start matches earliest encounter start',CONVERT(nvarchar(100),(SELECT CONVERT(nvarchar(10),MIN([START]),23) FROM clean.encounters)),CONVERT(nvarchar(100),
       (SELECT CONVERT(nvarchar(10),MIN([Date]),23) FROM clean.Calendar))),
(N'Calendar end matches latest encounter stop',CONVERT(nvarchar(100),(SELECT CONVERT(nvarchar(10),MAX([STOP]),23) FROM clean.encounters)),CONVERT(nvarchar(100),
       (SELECT CONVERT(nvarchar(10),MAX([Date]),23) FROM clean.Calendar))),
(N'Calendar missing dates',CONVERT(nvarchar(100),N'0'),CONVERT(nvarchar(100),(SELECT DATEDIFF(day,MIN([Date]),MAX([Date]))+1-COUNT_BIG(*) FROM clean.Calendar))),
(N'Project primary keys',CONVERT(nvarchar(100),N'6'),CONVERT(nvarchar(100),(SELECT COUNT(*) FROM sys.key_constraints WHERE [type]='PK' AND schema_id=SCHEMA_ID(N'clean')))),
(N'Enabled and trusted foreign keys', CONVERT(nvarchar(100), N'4'),
 CONVERT(nvarchar(100), (
     SELECT COUNT(*)
     FROM sys.foreign_keys
     WHERE schema_id = SCHEMA_ID(N'clean')
       AND is_disabled = 0
       AND is_not_trusted = 0
 ))),
 (N'Enabled unique indexes backing primary keys',CONVERT(nvarchar(100),N'6'),CONVERT(nvarchar(100),(SELECT COUNT(*) FROM sys.indexes WHERE OBJECT_SCHEMA_NAME(object_id)=N'clean' AND is_primary_key=1 AND is_unique=1 AND is_disabled=0))),
(N'Encounter details retain encounter grain',CONVERT(nvarchar(100),@count),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM report.EncounterDetail))),
(N'Yearly calendar joins retain encounter grain',CONVERT(nvarchar(100),@count),CONVERT(nvarchar(100),(SELECT SUM(Encounters) FROM report.EncounterByYear))),
(N'Calendar counts partial year 2022',CONVERT(nvarchar(100),N'220'),CONVERT(nvarchar(100),(SELECT Encounters FROM report.EncounterByYear WHERE [Year]=2022))),
(N'Procedure joins retain procedure grain',CONVERT(nvarchar(100),@pcount),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM clean.procedures p JOIN clean.encounters e ON e.Id=p.ENCOUNTER AND e.PATIENT=p.PATIENT))),
(N'Aggregated procedures reconcile',CONVERT(nvarchar(100),@pcount),CONVERT(nvarchar(100),(SELECT SUM(PROCEDURE_COUNT) FROM clean.encounters))),
(N'Procedure timing overlap counted once',CONVERT(nvarchar(100),N'1'),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM clean.procedures WHERE FLAG_BEFORE_ENCOUNTER=1 AND FLAG_AFTER_ENCOUNTER=1))),
(N'Outside flag equals either timing flag',CONVERT(nvarchar(100),N'0'),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM clean.procedures WHERE CONVERT(int,FLAG_OUTSIDE_ENCOUNTER)<>
        CASE WHEN FLAG_BEFORE_ENCOUNTER=1 OR FLAG_AFTER_ENCOUNTER=1 THEN 1 ELSE 0 END))),
(N'All mandatory checks ran',CONVERT(nvarchar(100),N'22'),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM audit.CheckResult WHERE RunId=@run AND Phase='Final'))),
(N'Clean summaries reconcile to all five published row counts',CONVERT(nvarchar(100),N'5'),CONVERT(nvarchar(100),(
    SELECT COUNT_BIG(*) FROM audit.DataSummary s
    JOIN (VALUES (N'patients',(SELECT COUNT_BIG(*) FROM clean.patients)),(N'encounters',@count),
      (N'procedures',@pcount),(N'payers',(SELECT COUNT_BIG(*) FROM clean.payers)),
      (N'organizations',(SELECT COUNT_BIG(*) FROM clean.organizations))) d(Dataset,PublishedRows)
    ON d.Dataset=s.Dataset AND d.PublishedRows=s.Rows_After WHERE s.RunId=@run)));

-- Reconcile cents both at encounter grain and after a one-row-per-encounter procedure rollup.
INSERT @actual (CheckName,Expected,Actual) VALUES
(N'Unreconciled encounter financial rows',CONVERT(nvarchar(100),N'0'),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM clean.encounters
   WHERE TOTAL_CLAIM_COST<>PAYER_COVERAGE+PATIENT_PAYS))),
(N'Project financial balance',CONVERT(nvarchar(100),N'0.00'),CONVERT(nvarchar(100),(SELECT CONVERT(decimal(21,2),
    CONVERT(decimal(21,2),TotalClaimCost)-CONVERT(decimal(21,2),TotalPayerCoverage)-CONVERT(decimal(21,2),TotalPatientPays))
    FROM report.ProjectKpis))),
(N'Nonzero claims with missing coverage rate',CONVERT(nvarchar(100),N'0'),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM clean.encounters WHERE TOTAL_CLAIM_COST>0 AND COVERAGE_RATE IS NULL))),
(N'Payer coverage ratios outside [0,1]',CONVERT(nvarchar(100),N'0'),CONVERT(nvarchar(100),(SELECT COUNT_BIG(*) FROM clean.encounters WHERE COVERAGE_RATE NOT BETWEEN 0 AND 1)));
WITH pc AS (SELECT ENCOUNTER,COUNT_BIG(*) AS ProcedureCount FROM clean.procedures GROUP BY ENCOUNTER)
INSERT @actual (CheckName,Expected,Actual)
SELECT N'Claims preserved after procedure rollup',N'101514375.52',CONVERT(decimal(21,2),SUM(e.TOTAL_CLAIM_COST))
FROM clean.encounters e LEFT JOIN pc ON pc.ENCOUNTER=e.Id;
INSERT @actual (CheckName,Expected,Actual)
SELECT N'No duplicate clean procedures on source columns',N'0',COUNT_BIG(*)
FROM (SELECT [START],[STOP],PATIENT,ENCOUNTER,CODE,[DESCRIPTION],BASE_COST,REASONCODE,REASONDESCRIPTION
    FROM clean.procedures GROUP BY [START],[STOP],PATIENT,ENCOUNTER,CODE,[DESCRIPTION],BASE_COST,REASONCODE,REASONDESCRIPTION
    HAVING COUNT_BIG(*)>1) d;

-- The independent notebook replay gave 3 January 2021 rows for this filter combination.
INSERT @actual (CheckName,Expected,Actual)
SELECT N'Filtered dashboard encounters',N'3',CONVERT(nvarchar(100),EncounterCount)
FROM report.DashboardKpis('20210101','20211231',N'Wellness',N'Female',N'Medicare','trends',N'January')
UNION ALL SELECT N'Filtered dashboard distinct patients',N'3',CONVERT(nvarchar(100),UniquePatients)
FROM report.DashboardKpis('20210101','20211231',N'Wellness',N'Female',N'Medicare','trends',N'January')
UNION ALL SELECT N'Filtered dashboard claims',N'9801.91',CONVERT(nvarchar(100),CONVERT(decimal(21,2),TotalClaims))
FROM report.DashboardKpis('20210101','20211231',N'Wellness',N'Female',N'Medicare','trends',N'January')
UNION ALL SELECT N'Filtered dashboard payer coverage',N'7734.66',CONVERT(nvarchar(100),CONVERT(decimal(21,2),PayerCovered))
FROM report.DashboardKpis('20210101','20211231',N'Wellness',N'Female',N'Medicare','trends',N'January');
INSERT @actual (CheckName,Expected,Actual)
SELECT N'End date includes last encounter at 20:27 UTC',N'1',EncounterCount
FROM report.DashboardKpis('20220205','20220205',N'All',N'All',N'All','overview',N'All');
INSERT @actual (CheckName,Expected,Actual)
SELECT N'Empty dashboard filter yields zero rows',N'0',EncounterCount
FROM report.DashboardKpis('19000101','19000101',N'All',N'All',N'All','overview',N'All');
INSERT @actual (CheckName,Expected,Actual)
SELECT N'Empty dashboard KPI defaults and missing mean coverage',N'1',
       CASE WHEN TotalClaims=0 AND PayerCovered=0 AND OutOfPocket=0 AND OverallCoverageRate=0
                 AND AvgDurationMinutes=0 AND MeanEncounterCoverageRate IS NULL THEN 1 ELSE 0 END
FROM report.DashboardKpis('19000101','19000101',N'All',N'All',N'All','overview',N'All');

-- Rerun check compares SHA-256 over ordered row representations, including engineered fields.
INSERT @actual (CheckName,Expected,Actual)
SELECT N'All six clean dataset hashes stable after reimport and refresh',N'6',COUNT_BIG(*)
FROM audit.RerunResult WHERE RunId=@run AND BeforeHash=AfterHash;

-- Compare actual elapsed minutes to seconds for a one-hour example to 1e-9 minutes.
-- For external statistical comparisons in Cell 09 use 1e-8 for rho/OLS and 1e-6 for H/chi-square.
INSERT @actual (CheckName,Expected,Actual)
SELECT N'Exactly one-hour duration agrees to 1e-9 minutes',N'1',
       CASE WHEN EXISTS (SELECT 1 FROM clean.encounters WHERE DATEADD(hour,1,[START])=[STOP]
                        AND ABS(DURATION_MIN-60.0)<1.0E-9) THEN 1 ELSE 0 END;

-- Always keep exact numeric verification output and the overall result visible in the grid.
SELECT CheckName AS [Check],Expected,COALESCE(Actual,N'<NULL>') AS Actual,
       CASE WHEN Actual=Expected THEN 'PASS' ELSE 'FAIL' END AS [PASS/FAIL]
FROM @actual ORDER BY CheckId;
SELECT COUNT(*) AS TotalChecks,COUNT(CASE WHEN Actual=Expected THEN 1 END) AS Passed,
       COUNT(CASE WHEN Actual<>Expected OR Actual IS NULL THEN 1 END) AS Failed FROM @actual;
GO












USE HospitalPatientRecords;
GO

SET XACT_ABORT ON;

DECLARE @Tables table (
    TableNumber int IDENTITY(1,1),
    TableName sysname
);

INSERT @Tables (TableName) VALUES
(N'DimCity'),
(N'DimPatient'),
(N'DimOrganization'),
(N'DimPayer'),
(N'DimDate'),
(N'DimEncounterType'),
(N'DimProcedureType'),
(N'DimClinicalReason'),
(N'FactEncounter'),
(N'FactProcedure');

DECLARE @Definition nvarchar(max) =
    OBJECT_DEFINITION(OBJECT_ID(N'analytics.RefreshModel'));

IF @Definition IS NULL
    THROW 50201, 'Cannot read analytics.RefreshModel.', 1;

-- Use ALTER to update the existing procedure.
DECLARE @ProcedurePosition int =
    CHARINDEX(N'PROCEDURE', UPPER(@Definition));

IF @ProcedurePosition = 0
    THROW 50202, 'Unexpected procedure definition.', 1;

SET @Definition =
    N'ALTER ' + SUBSTRING(@Definition, @ProcedurePosition, LEN(@Definition));

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @LockResult int;

    EXEC @LockResult = sys.sp_getapplock
        @Resource = N'HospitalPatientRecords.Publish',
        @LockMode = N'Exclusive',
        @LockOwner = N'Transaction',
        @LockTimeout = 10000;

    IF @LockResult < 0
        THROW 50203, 'Another project operation is running.', 1;

    DECLARE @Number int = 1;
    DECLARE @TableName sysname;
    DECLARE @Sql nvarchar(max);

    WHILE @Number <= 10
    BEGIN
        SELECT @TableName = TableName
        FROM @Tables
        WHERE TableNumber = @Number;

        IF OBJECT_ID(N'analytics.' + @TableName, N'U') IS NOT NULL
        BEGIN
            IF OBJECT_ID(N'dbo.' + @TableName) IS NOT NULL
                THROW 50204, 'A destination table name already exists.', 1;

            SET @Sql =
                N'ALTER SCHEMA dbo TRANSFER analytics.'
                + QUOTENAME(@TableName) + N';';

            EXEC sys.sp_executesql @Sql;
        END
        ELSE IF OBJECT_ID(N'dbo.' + @TableName, N'U') IS NULL
            THROW 50205, 'An expected model table is missing.', 1;

        SET @Definition = REPLACE(
            @Definition,
            N'analytics.' + @TableName,
            N'dbo.' + @TableName
        );

        SET @Number += 1;
    END;

    EXEC sys.sp_executesql @Definition;

    COMMIT TRANSACTION;

    SELECT
        SCHEMA_NAME(schema_id) AS SchemaName,
        name AS TableName
    FROM sys.tables
    WHERE schema_id = SCHEMA_ID(N'dbo')
      AND name IN (SELECT TableName FROM @Tables)
    ORDER BY name;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;

    THROW;
END CATCH;
GO