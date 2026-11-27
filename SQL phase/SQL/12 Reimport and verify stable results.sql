-- Cell 13: Reimport and verify stable results
-- Run in HospitalPatientRecords. No edits. Results show whether every published dataset and the calendar have the same ordered row hashes after reimport and refresh.
-- A separate SSMS query tab is fine. Execute the entire cell, including any GO lines.

USE HospitalPatientRecords;
GO

-- Hash every published row including its nulls. Sort row hashes by each table's key.
CREATE OR ALTER PROCEDURE audit.Fingerprints
AS
BEGIN
    SET NOCOUNT ON;
    SELECT N'patients' AS Dataset,HASHBYTES('SHA2_256',COALESCE(STRING_AGG(h.HashText,N'') WITHIN GROUP(ORDER BY p.Id),N'')) AS DatasetHash
    FROM clean.patients p CROSS APPLY (VALUES(CONVERT(nvarchar(max),HASHBYTES('SHA2_256',
       (SELECT p.* FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),2))) h(HashText)
    UNION ALL
    SELECT N'encounters',HASHBYTES('SHA2_256',COALESCE(STRING_AGG(h.HashText,N'') WITHIN GROUP(ORDER BY e.Id),N''))
    FROM clean.encounters e CROSS APPLY (VALUES(CONVERT(nvarchar(max),HASHBYTES('SHA2_256',
       (SELECT e.* FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),2))) h(HashText)
    UNION ALL
    SELECT N'procedures',HASHBYTES('SHA2_256',COALESCE(STRING_AGG(h.HashText,N'') WITHIN GROUP(ORDER BY p.ProcedureId),N''))
    FROM clean.procedures p CROSS APPLY (VALUES(CONVERT(nvarchar(max),HASHBYTES('SHA2_256',
       (SELECT p.* FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),2))) h(HashText)
    UNION ALL
    SELECT N'payers',HASHBYTES('SHA2_256',COALESCE(STRING_AGG(h.HashText,N'') WITHIN GROUP(ORDER BY p.Id),N''))
    FROM clean.payers p CROSS APPLY (VALUES(CONVERT(nvarchar(max),HASHBYTES('SHA2_256',
       (SELECT p.* FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),2))) h(HashText)
    UNION ALL
    SELECT N'organizations',HASHBYTES('SHA2_256',COALESCE(STRING_AGG(h.HashText,N'') WITHIN GROUP(ORDER BY o.Id),N''))
    FROM clean.organizations o CROSS APPLY (VALUES(CONVERT(nvarchar(max),HASHBYTES('SHA2_256',
       (SELECT o.* FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),2))) h(HashText)
    UNION ALL
    SELECT N'calendar',HASHBYTES('SHA2_256',COALESCE(STRING_AGG(h.HashText,N'') WITHIN GROUP(ORDER BY c.[Date]),N''))
    FROM clean.Calendar c CROSS APPLY (VALUES(CONVERT(nvarchar(max),HASHBYTES('SHA2_256',
       (SELECT c.* FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),2))) h(HashText);
END;
GO
-- Reuse the original successful import folder, so there is no second path setting.
DECLARE @priorRun bigint,@folder nvarchar(3000),@runId bigint,@priorImport bigint,@importedId bigint;
SELECT @priorRun=RunId,@priorImport=ImportId FROM audit.LatestPublication;
SELECT @folder=CsvFolder FROM audit.ImportRun WHERE ImportId=@priorImport;
IF @folder IS NULL THROW 50022,'A successful publication is required before the rerun.',1;
DECLARE @before table (Dataset sysname PRIMARY KEY,DatasetHash varbinary(32) NOT NULL);
DECLARE @after table (Dataset sysname PRIMARY KEY,DatasetHash varbinary(32) NOT NULL);
INSERT @before (Dataset,DatasetHash) EXEC audit.Fingerprints;
EXEC raw.ImportCsv @CsvFolder=@folder,@ImportedId=@importedId OUTPUT;
EXEC clean.Refresh @ExpectedImportId=@importedId,@PublishedRunId=@runId OUTPUT;
IF @runId IS NULL OR @runId=@priorRun THROW 50023,'The rerun produced no new publication.',1;
INSERT @after (Dataset,DatasetHash) EXEC audit.Fingerprints;
IF NOT EXISTS (SELECT 1 FROM audit.LatestPublication WHERE RunId=@runId)
    THROW 50025,'Another refresh replaced the publication during the rerun comparison.',1;
INSERT audit.RerunResult (RunId,Dataset,BeforeHash,AfterHash)
SELECT @runId,b.Dataset,b.DatasetHash,a.DatasetHash FROM @before b JOIN @after a ON a.Dataset=b.Dataset;
SELECT CONCAT(N'Rerun hash: ',Dataset) AS [Check],CONVERT(varchar(64),BeforeHash,2) AS Expected,
       CONVERT(varchar(64),AfterHash,2) AS Actual,CASE WHEN BeforeHash=AfterHash THEN 'PASS' ELSE 'FAIL' END AS [PASS/FAIL]
FROM audit.RerunResult WHERE RunId=@runId ORDER BY Dataset;
GO
