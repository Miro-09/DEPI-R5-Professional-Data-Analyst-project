-- Cell 05: Inspect imported files and raw data quality
-- Run in HospitalPatientRecords after Cell 04. Results show shapes, missingness, duplicates, previews, types,
-- category counts and encounter descriptive statistics. No edits.
-- A separate SSMS query tab is fine. Execute the entire cell, including any GO lines.

USE HospitalPatientRecords;
GO

-- Use a procedure to keep all raw profile scratch tables inside a single call.
CREATE OR ALTER PROCEDURE audit.RawProfile
AS
BEGIN
    SET NOCOUNT ON;
    CREATE TABLE #RawSummary (Dataset sysname, Rows_Before bigint, Columns_Before int,
                              Missing_Before bigint, Raw_Exact_Duplicates bigint);
    CREATE TABLE #RawMissing (Dataset sysname, ColumnName sysname, [RowCount] bigint, MissingCount bigint, MaxFieldUtf16Units bigint);

-- Raw profile for patients.
    INSERT #RawSummary
    SELECT N'patients', COUNT_BIG(*), 20,
           COALESCE(SUM(CONVERT(bigint,CASE WHEN raw.PandasNull([Id]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([BIRTHDATE]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([DEATHDATE]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([PREFIX]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([FIRST]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([LAST]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([SUFFIX]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([MAIDEN]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([MARITAL]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([RACE]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([ETHNICITY]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([GENDER]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([BIRTHPLACE]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([ADDRESS]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([CITY]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([STATE]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([COUNTY]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([ZIP]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([LAT]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([LON]) IS NULL THEN 1 ELSE 0 END)),0),
           COALESCE((SELECT SUM(DupCount-1) FROM (
              SELECT COUNT_BIG(*) AS DupCount FROM raw.patients
              GROUP BY CONVERT(varbinary(max),raw.PandasNull([Id])), CONVERT(varbinary(max),raw.PandasNull([BIRTHDATE])), CONVERT(varbinary(max),raw.PandasNull([DEATHDATE])), CONVERT(varbinary(max),raw.PandasNull([PREFIX])), CONVERT(varbinary(max),raw.PandasNull([FIRST])), CONVERT(varbinary(max),raw.PandasNull([LAST])), CONVERT(varbinary(max),raw.PandasNull([SUFFIX])), CONVERT(varbinary(max),raw.PandasNull([MAIDEN])), CONVERT(varbinary(max),raw.PandasNull([MARITAL])), CONVERT(varbinary(max),raw.PandasNull([RACE])), CONVERT(varbinary(max),raw.PandasNull([ETHNICITY])), CONVERT(varbinary(max),raw.PandasNull([GENDER])), CONVERT(varbinary(max),raw.PandasNull([BIRTHPLACE])), CONVERT(varbinary(max),raw.PandasNull([ADDRESS])), CONVERT(varbinary(max),raw.PandasNull([CITY])), CONVERT(varbinary(max),raw.PandasNull([STATE])), CONVERT(varbinary(max),raw.PandasNull([COUNTY])), CONVERT(varbinary(max),raw.PandasNull([ZIP])), CONVERT(varbinary(max),raw.PandasNull([LAT])), CONVERT(varbinary(max),raw.PandasNull([LON]))
           ) AS duplicates),0)
    FROM raw.patients;
    INSERT #RawMissing
    SELECT N'patients',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue),MAX(DATALENGTH(v.PresentValue))/2
    FROM raw.patients AS r
    CROSS APPLY (VALUES (N'Id',raw.PandasNull(r.[Id])), (N'BIRTHDATE',raw.PandasNull(r.[BIRTHDATE])), (N'DEATHDATE',raw.PandasNull(r.[DEATHDATE])), (N'PREFIX',raw.PandasNull(r.[PREFIX])), (N'FIRST',raw.PandasNull(r.[FIRST])), (N'LAST',raw.PandasNull(r.[LAST])), (N'SUFFIX',raw.PandasNull(r.[SUFFIX])), (N'MAIDEN',raw.PandasNull(r.[MAIDEN])), (N'MARITAL',raw.PandasNull(r.[MARITAL])), (N'RACE',raw.PandasNull(r.[RACE])), (N'ETHNICITY',raw.PandasNull(r.[ETHNICITY])), (N'GENDER',raw.PandasNull(r.[GENDER])), (N'BIRTHPLACE',raw.PandasNull(r.[BIRTHPLACE])), (N'ADDRESS',raw.PandasNull(r.[ADDRESS])), (N'CITY',raw.PandasNull(r.[CITY])), (N'STATE',raw.PandasNull(r.[STATE])), (N'COUNTY',raw.PandasNull(r.[COUNTY])), (N'ZIP',raw.PandasNull(r.[ZIP])), (N'LAT',raw.PandasNull(r.[LAT])), (N'LON',raw.PandasNull(r.[LON]))) AS v(ColumnName,PresentValue)
    GROUP BY v.ColumnName;

-- Raw profile for encounters.
    INSERT #RawSummary
    SELECT N'encounters', COUNT_BIG(*), 14,
           COALESCE(SUM(CONVERT(bigint,CASE WHEN raw.PandasNull([Id]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([START]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([STOP]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([PATIENT]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([ORGANIZATION]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([PAYER]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([ENCOUNTERCLASS]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([CODE]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([DESCRIPTION]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([BASE_ENCOUNTER_COST]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([TOTAL_CLAIM_COST]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([PAYER_COVERAGE]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([REASONCODE]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([REASONDESCRIPTION]) IS NULL THEN 1 ELSE 0 END)),0),
           COALESCE((SELECT SUM(DupCount-1) FROM (
              SELECT COUNT_BIG(*) AS DupCount FROM raw.encounters
              GROUP BY CONVERT(varbinary(max),raw.PandasNull([Id])), CONVERT(varbinary(max),raw.PandasNull([START])), CONVERT(varbinary(max),raw.PandasNull([STOP])), CONVERT(varbinary(max),raw.PandasNull([PATIENT])), CONVERT(varbinary(max),raw.PandasNull([ORGANIZATION])), CONVERT(varbinary(max),raw.PandasNull([PAYER])), CONVERT(varbinary(max),raw.PandasNull([ENCOUNTERCLASS])), CONVERT(varbinary(max),raw.PandasNull([CODE])), CONVERT(varbinary(max),raw.PandasNull([DESCRIPTION])), CONVERT(varbinary(max),raw.PandasNull([BASE_ENCOUNTER_COST])), CONVERT(varbinary(max),raw.PandasNull([TOTAL_CLAIM_COST])), CONVERT(varbinary(max),raw.PandasNull([PAYER_COVERAGE])), CONVERT(varbinary(max),raw.PandasNull([REASONCODE])), CONVERT(varbinary(max),raw.PandasNull([REASONDESCRIPTION]))
           ) AS duplicates),0)
    FROM raw.encounters;
    INSERT #RawMissing
    SELECT N'encounters',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue),MAX(DATALENGTH(v.PresentValue))/2
    FROM raw.encounters AS r
    CROSS APPLY (VALUES (N'Id',raw.PandasNull(r.[Id])), (N'START',raw.PandasNull(r.[START])), (N'STOP',raw.PandasNull(r.[STOP])), (N'PATIENT',raw.PandasNull(r.[PATIENT])), (N'ORGANIZATION',raw.PandasNull(r.[ORGANIZATION])), (N'PAYER',raw.PandasNull(r.[PAYER])), (N'ENCOUNTERCLASS',raw.PandasNull(r.[ENCOUNTERCLASS])), (N'CODE',raw.PandasNull(r.[CODE])), (N'DESCRIPTION',raw.PandasNull(r.[DESCRIPTION])), (N'BASE_ENCOUNTER_COST',raw.PandasNull(r.[BASE_ENCOUNTER_COST])), (N'TOTAL_CLAIM_COST',raw.PandasNull(r.[TOTAL_CLAIM_COST])), (N'PAYER_COVERAGE',raw.PandasNull(r.[PAYER_COVERAGE])), (N'REASONCODE',raw.PandasNull(r.[REASONCODE])), (N'REASONDESCRIPTION',raw.PandasNull(r.[REASONDESCRIPTION]))) AS v(ColumnName,PresentValue)
    GROUP BY v.ColumnName;

-- Raw profile for procedures.
    INSERT #RawSummary
    SELECT N'procedures', COUNT_BIG(*), 9,
           COALESCE(SUM(CONVERT(bigint,CASE WHEN raw.PandasNull([START]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([STOP]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([PATIENT]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([ENCOUNTER]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([CODE]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([DESCRIPTION]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([BASE_COST]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([REASONCODE]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([REASONDESCRIPTION]) IS NULL THEN 1 ELSE 0 END)),0),
           COALESCE((SELECT SUM(DupCount-1) FROM (
              SELECT COUNT_BIG(*) AS DupCount FROM raw.procedures
              GROUP BY CONVERT(varbinary(max),raw.PandasNull([START])), CONVERT(varbinary(max),raw.PandasNull([STOP])), CONVERT(varbinary(max),raw.PandasNull([PATIENT])), CONVERT(varbinary(max),raw.PandasNull([ENCOUNTER])), CONVERT(varbinary(max),raw.PandasNull([CODE])), CONVERT(varbinary(max),raw.PandasNull([DESCRIPTION])), CONVERT(varbinary(max),raw.PandasNull([BASE_COST])), CONVERT(varbinary(max),raw.PandasNull([REASONCODE])), CONVERT(varbinary(max),raw.PandasNull([REASONDESCRIPTION]))
           ) AS duplicates),0)
    FROM raw.procedures;
    INSERT #RawMissing
    SELECT N'procedures',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue),MAX(DATALENGTH(v.PresentValue))/2
    FROM raw.procedures AS r
    CROSS APPLY (VALUES (N'START',raw.PandasNull(r.[START])), (N'STOP',raw.PandasNull(r.[STOP])), (N'PATIENT',raw.PandasNull(r.[PATIENT])), (N'ENCOUNTER',raw.PandasNull(r.[ENCOUNTER])), (N'CODE',raw.PandasNull(r.[CODE])), (N'DESCRIPTION',raw.PandasNull(r.[DESCRIPTION])), (N'BASE_COST',raw.PandasNull(r.[BASE_COST])), (N'REASONCODE',raw.PandasNull(r.[REASONCODE])), (N'REASONDESCRIPTION',raw.PandasNull(r.[REASONDESCRIPTION]))) AS v(ColumnName,PresentValue)
    GROUP BY v.ColumnName;

-- Raw profile for payers.
    INSERT #RawSummary
    SELECT N'payers', COUNT_BIG(*), 7,
           COALESCE(SUM(CONVERT(bigint,CASE WHEN raw.PandasNull([Id]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([NAME]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([ADDRESS]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([CITY]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([STATE_HEADQUARTERED]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([ZIP]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([PHONE]) IS NULL THEN 1 ELSE 0 END)),0),
           COALESCE((SELECT SUM(DupCount-1) FROM (
              SELECT COUNT_BIG(*) AS DupCount FROM raw.payers
              GROUP BY CONVERT(varbinary(max),raw.PandasNull([Id])), CONVERT(varbinary(max),raw.PandasNull([NAME])), CONVERT(varbinary(max),raw.PandasNull([ADDRESS])), CONVERT(varbinary(max),raw.PandasNull([CITY])), CONVERT(varbinary(max),raw.PandasNull([STATE_HEADQUARTERED])), CONVERT(varbinary(max),raw.PandasNull([ZIP])), CONVERT(varbinary(max),raw.PandasNull([PHONE]))
           ) AS duplicates),0)
    FROM raw.payers;
    INSERT #RawMissing
    SELECT N'payers',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue),MAX(DATALENGTH(v.PresentValue))/2
    FROM raw.payers AS r
    CROSS APPLY (VALUES (N'Id',raw.PandasNull(r.[Id])), (N'NAME',raw.PandasNull(r.[NAME])), (N'ADDRESS',raw.PandasNull(r.[ADDRESS])), (N'CITY',raw.PandasNull(r.[CITY])), (N'STATE_HEADQUARTERED',raw.PandasNull(r.[STATE_HEADQUARTERED])), (N'ZIP',raw.PandasNull(r.[ZIP])), (N'PHONE',raw.PandasNull(r.[PHONE]))) AS v(ColumnName,PresentValue)
    GROUP BY v.ColumnName;

-- Raw profile for organizations.
    INSERT #RawSummary
    SELECT N'organizations', COUNT_BIG(*), 8,
           COALESCE(SUM(CONVERT(bigint,CASE WHEN raw.PandasNull([Id]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([NAME]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([ADDRESS]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([CITY]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([STATE]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([ZIP]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([LAT]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([LON]) IS NULL THEN 1 ELSE 0 END)),0),
           COALESCE((SELECT SUM(DupCount-1) FROM (
              SELECT COUNT_BIG(*) AS DupCount FROM raw.organizations
              GROUP BY CONVERT(varbinary(max),raw.PandasNull([Id])), CONVERT(varbinary(max),raw.PandasNull([NAME])), CONVERT(varbinary(max),raw.PandasNull([ADDRESS])), CONVERT(varbinary(max),raw.PandasNull([CITY])), CONVERT(varbinary(max),raw.PandasNull([STATE])), CONVERT(varbinary(max),raw.PandasNull([ZIP])), CONVERT(varbinary(max),raw.PandasNull([LAT])), CONVERT(varbinary(max),raw.PandasNull([LON]))
           ) AS duplicates),0)
    FROM raw.organizations;
    INSERT #RawMissing
    SELECT N'organizations',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue),MAX(DATALENGTH(v.PresentValue))/2
    FROM raw.organizations AS r
    CROSS APPLY (VALUES (N'Id',raw.PandasNull(r.[Id])), (N'NAME',raw.PandasNull(r.[NAME])), (N'ADDRESS',raw.PandasNull(r.[ADDRESS])), (N'CITY',raw.PandasNull(r.[CITY])), (N'STATE',raw.PandasNull(r.[STATE])), (N'ZIP',raw.PandasNull(r.[ZIP])), (N'LAT',raw.PandasNull(r.[LAT])), (N'LON',raw.PandasNull(r.[LON]))) AS v(ColumnName,PresentValue)
    GROUP BY v.ColumnName;

-- Raw profile for data_dictionary.
    INSERT #RawSummary
    SELECT N'data_dictionary', COUNT_BIG(*), 3,
           COALESCE(SUM(CONVERT(bigint,CASE WHEN raw.PandasNull([Table]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([Field]) IS NULL THEN 1 ELSE 0 END+CASE WHEN raw.PandasNull([Description]) IS NULL THEN 1 ELSE 0 END)),0),
           COALESCE((SELECT SUM(DupCount-1) FROM (
              SELECT COUNT_BIG(*) AS DupCount FROM raw.data_dictionary
              GROUP BY CONVERT(varbinary(max),raw.PandasNull([Table])), CONVERT(varbinary(max),raw.PandasNull([Field])), CONVERT(varbinary(max),raw.PandasNull([Description]))
           ) AS duplicates),0)
    FROM raw.data_dictionary;
    INSERT #RawMissing
    SELECT N'data_dictionary',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue),MAX(DATALENGTH(v.PresentValue))/2
    FROM raw.data_dictionary AS r
    CROSS APPLY (VALUES (N'Table',raw.PandasNull(r.[Table])), (N'Field',raw.PandasNull(r.[Field])), (N'Description',raw.PandasNull(r.[Description]))) AS v(ColumnName,PresentValue)
    GROUP BY v.ColumnName;

-- Shapes, per-column missing counts and import field widths.
    SELECT * FROM #RawSummary ORDER BY Dataset;
    SELECT Dataset,ColumnName,MissingCount,MaxFieldUtf16Units,
           CONVERT(decimal(7,2),100.0*MissingCount/NULLIF([RowCount],0)) AS MissingPercent
    FROM #RawMissing ORDER BY Dataset,ColumnName;
    SELECT OBJECT_NAME(object_id) AS Dataset,column_id,name AS ColumnName,TYPE_NAME(user_type_id) AS StagingType,
           CASE WHEN name IN (N'LAT',N'LON',N'BASE_ENCOUNTER_COST',N'TOTAL_CLAIM_COST',N'PAYER_COVERAGE',N'BASE_COST')
                THEN 'numeric' WHEN name IN (N'BIRTHDATE',N'DEATHDATE',N'START',N'STOP') THEN 'ISO date/time text'
                ELSE 'text' END AS SourceRole
    FROM sys.columns WHERE object_id IN (OBJECT_ID(N'raw.patients'),OBJECT_ID(N'raw.encounters'),
         OBJECT_ID(N'raw.procedures'),OBJECT_ID(N'raw.payers'),OBJECT_ID(N'raw.organizations'),
         OBJECT_ID(N'raw.data_dictionary'))
    ORDER BY Dataset,column_id;
    SELECT [Table],[Field],[Description] FROM raw.data_dictionary WHERE [Description] LIKE N'%,%';

    -- Notebook previews in source order, plus the complete dictionary.
    SELECT TOP (5) r.* FROM raw.patients r LEFT JOIN raw.SourceOrder o ON o.Dataset=N'patients' AND o.LookupKey=r.Id
    ORDER BY o.SourceRow,r.Id;
    SELECT TOP (5) r.* FROM raw.encounters r LEFT JOIN raw.SourceOrder o ON o.Dataset=N'encounters' AND o.LookupKey=r.Id
    ORDER BY o.SourceRow,r.Id;
    SELECT TOP (5) r.* FROM raw.procedures r LEFT JOIN raw.SourceOrder o ON o.Dataset=N'procedures'
        AND o.LookupKey=CONCAT(r.[START],N',',r.[STOP],N',',r.PATIENT,N',',r.ENCOUNTER,N',',r.CODE)
    ORDER BY o.SourceRow,r.[START],r.ENCOUNTER;
    SELECT r.* FROM raw.payers r LEFT JOIN raw.SourceOrder o ON o.Dataset=N'payers' AND o.LookupKey=r.Id
    ORDER BY o.SourceRow,r.Id;
    SELECT r.* FROM raw.organizations r LEFT JOIN raw.SourceOrder o ON o.Dataset=N'organizations' AND o.LookupKey=r.Id
    ORDER BY o.SourceRow,r.Id;
    SELECT [Table],[Field],[Description] FROM raw.data_dictionary;

    -- Raw category charts and numeric encounter describe output.
    SELECT GENDER,COUNT_BIG(*) AS Patients,100.0*COUNT_BIG(*)/NULLIF(SUM(COUNT_BIG(*)) OVER(),0) AS PercentOfKnown
    FROM raw.patients WHERE raw.PandasNull(GENDER) IS NOT NULL GROUP BY GENDER ORDER BY Patients DESC,GENDER;
    SELECT ENCOUNTERCLASS,COUNT_BIG(*) AS Encounters FROM raw.encounters
    WHERE raw.PandasNull(ENCOUNTERCLASS) IS NOT NULL GROUP BY ENCOUNTERCLASS ORDER BY Encounters DESC,ENCOUNTERCLASS;
    WITH numbers AS (
        SELECT x.Metric,TRY_CONVERT(float,raw.PandasNull(x.Value)) AS Amount
        FROM raw.encounters e CROSS APPLY (VALUES
        ('CODE',e.CODE),('BASE_ENCOUNTER_COST',e.BASE_ENCOUNTER_COST),('TOTAL_CLAIM_COST',e.TOTAL_CLAIM_COST),
        ('PAYER_COVERAGE',e.PAYER_COVERAGE),('REASONCODE',e.REASONCODE)) x(Metric,Value)
    ), quartiles AS (
        SELECT Metric,Amount,
            PERCENTILE_CONT(0.25) WITHIN GROUP (ORDER BY Amount) OVER(PARTITION BY Metric) AS Q1,
            PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY Amount) OVER(PARTITION BY Metric) AS Median,
            PERCENTILE_CONT(0.75) WITHIN GROUP (ORDER BY Amount) OVER(PARTITION BY Metric) AS Q3
        FROM numbers
    )
    SELECT Metric,COUNT_BIG(Amount) AS [Count],AVG(Amount) AS Mean,STDEV(Amount) AS SampleStdDev,
           MIN(Amount) AS Minimum,MAX(Q1) AS Q1,MAX(Median) AS Median,MAX(Q3) AS Q3,MAX(Amount) AS Maximum
    FROM quartiles GROUP BY Metric ORDER BY Metric;
END;
GO
EXEC audit.RawProfile;
GO