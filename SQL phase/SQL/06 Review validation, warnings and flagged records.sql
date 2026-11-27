-- Cell 07: Review validation, warnings and flagged records
-- Run in HospitalPatientRecords after attempting Cell 06. No edits. Results include the latest attempt, its quality reports and the current published review rows.
-- A separate SSMS query tab is fine. Execute the entire cell, including any GO lines.

USE HospitalPatientRecords;
GO

-- Current publication and latest completed attempt can be different after a failed refresh.
CREATE OR ALTER VIEW audit.LatestPublication AS
SELECT r.RunId,r.ImportId,r.CompletedUtc,r.[Status],r.[Message]
FROM audit.RefreshRun r JOIN audit.PublicationState s ON s.RunId=r.RunId WHERE s.Singleton=1;
GO
CREATE OR ALTER VIEW audit.LatestAttempt AS
SELECT TOP (1) RunId,ImportId,CompletedUtc,[Status],[Message]
FROM audit.RefreshRun WHERE CompletedUtc IS NOT NULL ORDER BY CompletedUtc DESC,RunId DESC;
GO
CREATE OR ALTER VIEW audit.EncounterFlags AS
SELECT e.Id,e.SourceRow,e.PATIENT,e.[START],e.[STOP],e.ENCOUNTERCLASS,e.TOTAL_CLAIM_COST,e.DURATION_MIN,
       p.DEATHDATE AS PATIENT_DEATHDATE,
       CASE WHEN e.FLAG_AFTER_DEATH=1 THEN DATEDIFF_BIG(microsecond,p.DEATHDATE,e.[START])/86400000000.0 END AS DAYS_AFTER_DEATH,
       e.FLAG_BEFORE_BIRTH,e.FLAG_AFTER_DEATH,e.FLAG_INVALID_TIME,e.FLAG_ZERO_COST,e.FLAG_NEGATIVE_COST,
       e.FLAG_COVERAGE_GT_COST,e.FLAG_COST_OUTLIER,e.FLAG_EXTREME_DURATION
FROM clean.encounters e JOIN clean.patients p ON p.Id=e.PATIENT
WHERE e.FLAG_BEFORE_BIRTH=1 OR e.FLAG_AFTER_DEATH=1 OR e.FLAG_INVALID_TIME=1 OR e.FLAG_ZERO_COST=1
   OR e.FLAG_NEGATIVE_COST=1 OR e.FLAG_COVERAGE_GT_COST=1 OR e.FLAG_COST_OUTLIER=1 OR e.FLAG_EXTREME_DURATION=1;
GO
CREATE OR ALTER VIEW audit.ProcedureFlags AS
SELECT ProcedureId,ENCOUNTER,PATIENT,CODE,[START],[STOP],BASE_COST,ENCOUNTER_START,ENCOUNTER_STOP,
       HOURS_BEFORE_ENCOUNTER,HOURS_AFTER_ENCOUNTER,FLAG_BEFORE_ENCOUNTER,FLAG_AFTER_ENCOUNTER,
       FLAG_OUTSIDE_ENCOUNTER,FLAG_PATIENT_MISMATCH,FLAG_INVALID_TIME,FLAG_NEGATIVE_COST,FLAG_COST_OUTLIER
FROM clean.procedures WHERE FLAG_OUTSIDE_ENCOUNTER=1 OR FLAG_PATIENT_MISMATCH=1
   OR FLAG_INVALID_TIME=1 OR FLAG_NEGATIVE_COST=1 OR FLAG_COST_OUTLIER=1;
GO
CREATE OR ALTER VIEW audit.AfterDeathSummary AS
SELECT COUNT_BIG(*) AS TotalEncounters,
       COUNT_BIG(CASE WHEN FLAG_AFTER_DEATH=1 THEN 1 END) AS EncountersAfterDeath,
       COUNT(DISTINCT CASE WHEN FLAG_AFTER_DEATH=1 THEN PATIENT END) AS AffectedPatients,
       CONVERT(decimal(7,2),100.0*COUNT_BIG(CASE WHEN FLAG_AFTER_DEATH=1 THEN 1 END)/NULLIF(COUNT_BIG(*),0)) AS PercentageOfEncounters
FROM clean.encounters;
GO
CREATE OR ALTER VIEW audit.ProcedureTimingReport AS
SELECT COUNT_BIG(CASE WHEN FLAG_BEFORE_ENCOUNTER=1 THEN 1 END) AS ProceduresBeforeEncounter,
       COUNT_BIG(CASE WHEN FLAG_AFTER_ENCOUNTER=1 THEN 1 END) AS ProceduresAfterEncounter,
       COUNT_BIG(CASE WHEN FLAG_OUTSIDE_ENCOUNTER=1 THEN 1 END) AS ProceduresOutsideEncounter
FROM clean.procedures;
GO
CREATE OR ALTER VIEW audit.LogicalValidationReport AS
SELECT FlagName,SUM(Encounters) AS Encounters,SUM(Procedures) AS Procedures
FROM (
    SELECT x.FlagName,COUNT_BIG(CASE WHEN x.IsSet=1 THEN 1 END) AS Encounters,CONVERT(bigint,0) AS Procedures
    FROM clean.encounters e CROSS APPLY (VALUES
        ('FLAG_BEFORE_BIRTH',e.FLAG_BEFORE_BIRTH),('FLAG_AFTER_DEATH',e.FLAG_AFTER_DEATH),
        ('FLAG_INVALID_TIME',e.FLAG_INVALID_TIME),('FLAG_ZERO_COST',e.FLAG_ZERO_COST),
        ('FLAG_NEGATIVE_COST',e.FLAG_NEGATIVE_COST),('FLAG_COVERAGE_GT_COST',e.FLAG_COVERAGE_GT_COST)) x(FlagName,IsSet)
    GROUP BY x.FlagName
    UNION ALL
    SELECT x.FlagName,0,COUNT_BIG(CASE WHEN x.IsSet=1 THEN 1 END)
    FROM clean.procedures p CROSS APPLY (VALUES
        ('FLAG_INVALID_TIME',p.FLAG_INVALID_TIME),('FLAG_NEGATIVE_COST',p.FLAG_NEGATIVE_COST),
        ('FLAG_PATIENT_MISMATCH',p.FLAG_PATIENT_MISMATCH),('FLAG_OUTSIDE_ENCOUNTER',p.FLAG_OUTSIDE_ENCOUNTER)) x(FlagName,IsSet)
    GROUP BY x.FlagName
) d GROUP BY FlagName;
GO
-- Inspect report history and the most recent completed validation attempt.
SELECT TOP (10) * FROM audit.ImportRun ORDER BY ImportId DESC;
SELECT * FROM audit.LatestAttempt;
SELECT * FROM audit.LatestPublication;
DECLARE @runId bigint=(SELECT RunId FROM audit.LatestAttempt);
SELECT * FROM audit.DataSummary WHERE RunId=@runId ORDER BY Dataset;
SELECT Phase,Dataset,ColumnName,MissingCount,
       CONVERT(decimal(7,2),100.0*MissingCount/NULLIF([RowCount],0)) AS MissingPercent
FROM audit.MissingValue WHERE RunId=@runId AND MissingCount>0 ORDER BY Phase,Dataset,ColumnName;
SELECT Dataset,CheckName AS ColumnName,IssueCount AS ConversionErrors FROM audit.CheckResult
WHERE RunId=@runId AND Phase='Conversion' ORDER BY Dataset,CheckName;
SELECT Dataset,CheckName AS ColumnName,IssueCount AS UnexpectedCount FROM audit.CheckResult
WHERE RunId=@runId AND Phase='Category' ORDER BY Dataset,CheckName;
SELECT Dataset,[Exact Duplicates],[Missing Primary Keys],[Rows With Duplicate Keys]
FROM (SELECT Dataset,CheckName,IssueCount FROM audit.CheckResult WHERE RunId=@runId AND Phase='Duplicate') d
PIVOT (MAX(IssueCount) FOR CheckName IN ([Exact Duplicates],[Missing Primary Keys],[Rows With Duplicate Keys])) p
ORDER BY Dataset;
SELECT Phase,Dataset,CheckName,Severity,IssueCount FROM audit.CheckResult
WHERE RunId=@runId AND Phase IN('Integrity','Validation','Quality') ORDER BY Phase,Dataset,CheckName;
SELECT Dataset,CheckName,CONVERT(bit,CASE WHEN IssueCount=0 THEN 1 ELSE 0 END) AS Passed,IssueCount
FROM audit.CheckResult WHERE RunId=@runId AND Phase='Final' ORDER BY Dataset,CheckName;
SELECT Severity,SUM(IssueCount) AS IssueCount FROM audit.CheckResult
WHERE RunId=@runId AND Phase='Quality' GROUP BY Severity ORDER BY Severity;
SELECT Phase,Dataset,CheckName,RecordKey,Detail FROM audit.FlaggedInput WHERE RunId=@runId ORDER BY FindingId;

-- Published quality reports and record previews.
SELECT * FROM audit.LogicalValidationReport ORDER BY FlagName;
SELECT * FROM audit.AfterDeathSummary;
SELECT * FROM audit.ProcedureTimingReport;
SELECT Dataset,CheckName AS OutlierType,IssueCount AS FlaggedRecords FROM audit.CheckResult
WHERE RunId=(SELECT RunId FROM audit.LatestPublication) AND Phase='Quality'
  AND CheckName IN(N'Encounter Cost Outliers',N'Procedure Cost Outliers',N'Extreme Encounter Durations')
ORDER BY Dataset,CheckName;
SELECT COUNT_BIG(CASE WHEN FLAG_INVALID_AGE=1 THEN 1 END) AS InvalidAges,
       COUNT_BIG(CASE WHEN AGE IS NULL THEN 1 END) AS MissingAges,
       COUNT_BIG(CASE WHEN IS_DECEASED=1 THEN 1 END) AS DeceasedPatients FROM clean.patients;
SELECT x.Field,x.Value,COUNT_BIG(*) AS Frequency
FROM clean.patients p CROSS APPLY (VALUES ('GENDER',p.GENDER),('MARITAL',p.MARITAL),('RACE',p.RACE),('ETHNICITY',p.ETHNICITY)) x(Field,Value)
WHERE x.Value IS NOT NULL GROUP BY x.Field,x.Value ORDER BY x.Field,Frequency DESC,x.Value;
SELECT TOP(5) p.FULL_NAME,p.BIRTHDATE,p.DEATHDATE,p.IS_DECEASED,p.AGE,p.AGE_GROUP
FROM clean.patients p LEFT JOIN raw.SourceOrder o ON o.Dataset=N'patients' AND o.LookupKey=p.Id ORDER BY o.SourceRow,p.Id;
SELECT TOP(5) * FROM clean.encounters ORDER BY SourceRow,Id;
SELECT TOP(5) PROCEDURE_DATE,[YEAR],DURATION_MIN,BASE_COST FROM clean.procedures ORDER BY ProcedureId;
SELECT TOP(20) * FROM audit.EncounterFlags WHERE FLAG_AFTER_DEATH=1 ORDER BY SourceRow,Id;
SELECT TOP(20) * FROM audit.ProcedureFlags WHERE FLAG_OUTSIDE_ENCOUNTER=1 ORDER BY ProcedureId;
GO