-- Cell 08: Run the four relational queries
-- Run in HospitalPatientRecords after successful publication. No edits. Results show the calendar preview and four notebook SQL outputs.
-- A separate SSMS query tab is fine. Execute the entire cell, including any GO lines.

USE HospitalPatientRecords;
GO

-- Query 1. Encounter detail at one row per encounter.
CREATE OR ALTER VIEW report.EncounterDetail AS
SELECT e.Id,e.[START],e.ENCOUNTERCLASS,e.[DESCRIPTION],e.TOTAL_CLAIM_COST,e.PAYER_COVERAGE,
       p.GENDER,p.BIRTHDATE,p.CITY,y.[NAME] AS Payer
FROM clean.encounters e JOIN clean.patients p ON p.Id=e.PATIENT JOIN clean.payers y ON y.Id=e.PAYER;
GO
-- Query 2. Encounters and average claim by payer.
CREATE OR ALTER VIEW report.EncounterByPayer AS
SELECT y.[NAME] AS Payer,COUNT_BIG(*) AS Encounters,CONVERT(decimal(19,2),AVG(e.TOTAL_CLAIM_COST)) AS AvgCost
FROM clean.encounters e JOIN clean.payers y ON y.Id=e.PAYER GROUP BY y.[NAME];
GO
-- Query 3. Top ten procedure descriptions.
CREATE OR ALTER VIEW report.TopProcedures AS
SELECT TOP(10) [DESCRIPTION],COUNT_BIG(*) AS Times
FROM clean.procedures GROUP BY [DESCRIPTION] ORDER BY Times DESC,[DESCRIPTION];
GO
-- Query 4. Calendar year counts include the partial 2022 year.
CREATE OR ALTER VIEW report.EncounterByYear AS
SELECT c.[Year],COUNT_BIG(*) AS Encounters
FROM clean.encounters e JOIN clean.Calendar c ON c.[Date]=e.ENCOUNTER_DATE GROUP BY c.[Year];
GO
SELECT TOP(5) * FROM clean.Calendar ORDER BY [Date];
SELECT d.* FROM report.EncounterDetail d JOIN clean.encounters e ON e.Id=d.Id ORDER BY e.SourceRow,e.Id;
SELECT * FROM report.EncounterByPayer ORDER BY Encounters DESC,Payer;
SELECT * FROM report.TopProcedures ORDER BY Times DESC,[DESCRIPTION];
SELECT * FROM report.EncounterByYear ORDER BY [Year];
GO