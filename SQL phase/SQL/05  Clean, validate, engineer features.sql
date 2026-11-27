-- Cell 06: Clean, validate, engineer features and publish
-- Run in HospitalPatientRecords after a successful Cell 04. No edits. Results show the latest refresh status.
-- A critical failure rolls back clean publication. Run Cell 07 to see the persisted diagnostics.
-- A separate SSMS query tab is fine. Execute the entire cell, including any GO lines.

USE HospitalPatientRecords;
GO

-- Hold raw and clean publication under the same transaction-owned lock.
CREATE OR ALTER PROCEDURE clean.Refresh @ExpectedImportId bigint=NULL,@PublishedRunId bigint=NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET LANGUAGE us_english;
    IF @@TRANCOUNT<>0 THROW 50011, 'Run the refresh outside an open transaction.', 1;
    DECLARE @runId bigint,@importId bigint,@lockResult int,@message nvarchar(4000),
            @reference date,@minDate date,@maxDate date,@status varchar(30),@phase varchar(35)='Source';
    -- Table variables keep diagnostic rows available after a transaction rollback.
    DECLARE @checks table (Phase varchar(35),Dataset sysname,CheckName nvarchar(150),
                           IssueCount bigint,Severity varchar(15),PRIMARY KEY(Phase,Dataset,CheckName));
    DECLARE @missing table (Phase varchar(30),Dataset sysname,ColumnName sysname,[RowCount] bigint,MissingCount bigint,
                            PRIMARY KEY(Phase,Dataset,ColumnName));
    DECLARE @flagged table (Phase varchar(35),Dataset sysname,CheckName nvarchar(150),
                            RecordKey nvarchar(512),Detail nvarchar(max));
    DECLARE @summary table (Dataset sysname PRIMARY KEY, RowsBefore bigint, ColumnCount int, MissingBefore bigint,
                           RawDuplicates bigint, RowsAfter bigint, MissingAfter bigint);

    INSERT audit.RefreshRun ([Status]) VALUES ('RUNNING');
    SET @runId=SCOPE_IDENTITY();
    BEGIN TRY
      BEGIN TRANSACTION;
      EXEC @lockResult=sys.sp_getapplock @Resource=N'HospitalPatientRecords.Publish',
          @LockMode=N'Exclusive',@LockOwner=N'Transaction',@LockTimeout=60000;
      IF @lockResult<0 THROW 50010, 'Could not acquire the project publish lock.', 1;
      SELECT @importId=ImportId FROM raw.ImportState WHERE Singleton=1;
      IF @importId IS NULL THROW 50012, 'Run Cell 04 successfully before refreshing clean data.', 1;

      IF @ExpectedImportId IS NOT NULL AND @ExpectedImportId<>@importId
          THROW 50024,'Another import replaced the input selected for this rerun.',1;

      -- Convert types and capture conversion failures before transforming categories.
      SET @phase='Conversion';

-- Stage patients and retain unconverted inputs for diagnostics.

SELECT clean.NormalizeText(raw.PandasNull(r.[Id])) AS [Id],
             clean.UtcDateTime(raw.PandasNull(r.[BIRTHDATE])) AS [BIRTHDATE],
             clean.UtcDateTime(raw.PandasNull(r.[DEATHDATE])) AS [DEATHDATE],
             clean.NormalizeText(raw.PandasNull(r.[PREFIX])) AS [PREFIX],
             clean.NormalizeText(raw.PandasNull(r.[FIRST])) AS [FIRST],
             clean.NormalizeText(raw.PandasNull(r.[LAST])) AS [LAST],
             clean.NormalizeText(raw.PandasNull(r.[SUFFIX])) AS [SUFFIX],
             clean.NormalizeText(raw.PandasNull(r.[MAIDEN])) AS [MAIDEN],
             clean.NormalizeText(raw.PandasNull(r.[MARITAL])) AS [MARITAL],
             clean.NormalizeText(raw.PandasNull(r.[RACE])) AS [RACE],
             clean.NormalizeText(raw.PandasNull(r.[ETHNICITY])) AS [ETHNICITY],
             clean.NormalizeText(raw.PandasNull(r.[GENDER])) AS [GENDER],
             clean.NormalizeText(raw.PandasNull(r.[BIRTHPLACE])) AS [BIRTHPLACE],
             clean.NormalizeText(raw.PandasNull(r.[ADDRESS])) AS [ADDRESS],
             clean.NormalizeText(raw.PandasNull(r.[CITY])) AS [CITY],
             clean.NormalizeText(raw.PandasNull(r.[STATE])) AS [STATE],
             clean.NormalizeText(raw.PandasNull(r.[COUNTY])) AS [COUNTY],
             clean.TextCode(raw.PandasNull(r.[ZIP]),5) AS [ZIP],
             TRY_CONVERT(float,clean.NormalizeText(raw.PandasNull(r.[LAT]))) AS [LAT],
             TRY_CONVERT(float,clean.NormalizeText(raw.PandasNull(r.[LON]))) AS [LON],
             raw.PandasNull(r.[BIRTHDATE]) AS [Raw_BIRTHDATE],
             raw.PandasNull(r.[DEATHDATE]) AS [Raw_DEATHDATE],
             raw.PandasNull(r.[LAT]) AS [Raw_LAT],
             raw.PandasNull(r.[LON]) AS [Raw_LON]
      INTO #s_patients
      FROM raw.patients r;

INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Conversion',N'patients',v.CheckName,r.Id,v.Detail
      FROM #s_patients AS r
      CROSS APPLY (VALUES
          (N'BIRTHDATE',CASE WHEN r.[Raw_BIRTHDATE] IS NOT NULL AND (r.[BIRTHDATE] IS NULL) THEN 1 ELSE 0 END,r.[Raw_BIRTHDATE]),
          (N'DEATHDATE',CASE WHEN r.[Raw_DEATHDATE] IS NOT NULL AND (r.[DEATHDATE] IS NULL) THEN 1 ELSE 0 END,r.[Raw_DEATHDATE]),
          (N'LAT',CASE WHEN r.[Raw_LAT] IS NOT NULL AND (r.[LAT] IS NULL) THEN 1 ELSE 0 END,r.[Raw_LAT]),
          (N'LON',CASE WHEN r.[Raw_LON] IS NOT NULL AND (r.[LON] IS NULL) THEN 1 ELSE 0 END,r.[Raw_LON])) v(CheckName,Failed,Detail)
      WHERE v.Failed=1;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Conversion',N'patients',n.CheckName,COUNT_BIG(f.CheckName),'Critical'
      FROM (VALUES (N'BIRTHDATE'), (N'DEATHDATE'), (N'LAT'), (N'LON')) n(CheckName)
      LEFT JOIN @flagged f ON f.Phase='Conversion' AND f.Dataset=N'patients' AND f.CheckName=n.CheckName
      GROUP BY n.CheckName;

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'Raw',N'patients',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM raw.patients r
      CROSS APPLY (VALUES (N'Id',raw.PandasNull(r.[Id])), (N'BIRTHDATE',raw.PandasNull(r.[BIRTHDATE])), (N'DEATHDATE',raw.PandasNull(r.[DEATHDATE])), (N'PREFIX',raw.PandasNull(r.[PREFIX])), (N'FIRST',raw.PandasNull(r.[FIRST])), (N'LAST',raw.PandasNull(r.[LAST])), (N'SUFFIX',raw.PandasNull(r.[SUFFIX])), (N'MAIDEN',raw.PandasNull(r.[MAIDEN])), (N'MARITAL',raw.PandasNull(r.[MARITAL])), (N'RACE',raw.PandasNull(r.[RACE])), (N'ETHNICITY',raw.PandasNull(r.[ETHNICITY])), (N'GENDER',raw.PandasNull(r.[GENDER])), (N'BIRTHPLACE',raw.PandasNull(r.[BIRTHPLACE])), (N'ADDRESS',raw.PandasNull(r.[ADDRESS])), (N'CITY',raw.PandasNull(r.[CITY])), (N'STATE',raw.PandasNull(r.[STATE])), (N'COUNTY',raw.PandasNull(r.[COUNTY])), (N'ZIP',raw.PandasNull(r.[ZIP])), (N'LAT',raw.PandasNull(r.[LAT])), (N'LON',raw.PandasNull(r.[LON]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

INSERT @summary (Dataset,RowsBefore,ColumnCount,MissingBefore,RawDuplicates,RowsAfter,MissingAfter)
      SELECT N'patients',COUNT_BIG(*),20,
             COALESCE((SELECT SUM(MissingCount) FROM @missing WHERE Phase='Raw' AND Dataset=N'patients'),0),
             COALESCE((SELECT SUM(DupCount-1) FROM (SELECT COUNT_BIG(*) AS DupCount FROM raw.patients
                 GROUP BY CONVERT(varbinary(max),raw.PandasNull([Id])), CONVERT(varbinary(max),raw.PandasNull([BIRTHDATE])), CONVERT(varbinary(max),raw.PandasNull([DEATHDATE])), CONVERT(varbinary(max),raw.PandasNull([PREFIX])), CONVERT(varbinary(max),raw.PandasNull([FIRST])), CONVERT(varbinary(max),raw.PandasNull([LAST])), CONVERT(varbinary(max),raw.PandasNull([SUFFIX])), CONVERT(varbinary(max),raw.PandasNull([MAIDEN])), CONVERT(varbinary(max),raw.PandasNull([MARITAL])), CONVERT(varbinary(max),raw.PandasNull([RACE])), CONVERT(varbinary(max),raw.PandasNull([ETHNICITY])), CONVERT(varbinary(max),raw.PandasNull([GENDER])), CONVERT(varbinary(max),raw.PandasNull([BIRTHPLACE])), CONVERT(varbinary(max),raw.PandasNull([ADDRESS])), CONVERT(varbinary(max),raw.PandasNull([CITY])), CONVERT(varbinary(max),raw.PandasNull([STATE])), CONVERT(varbinary(max),raw.PandasNull([COUNTY])), CONVERT(varbinary(max),raw.PandasNull([ZIP])), CONVERT(varbinary(max),raw.PandasNull([LAT])), CONVERT(varbinary(max),raw.PandasNull([LON]))) d),0),0,0
      FROM raw.patients;

-- Stage encounters and retain unconverted inputs for diagnostics.

SELECT clean.NormalizeText(raw.PandasNull(r.[Id])) AS [Id],
             clean.UtcDateTime(raw.PandasNull(r.[START])) AS [START],
             clean.UtcDateTime(raw.PandasNull(r.[STOP])) AS [STOP],
             clean.NormalizeText(raw.PandasNull(r.[PATIENT])) AS [PATIENT],
             clean.NormalizeText(raw.PandasNull(r.[ORGANIZATION])) AS [ORGANIZATION],
             clean.NormalizeText(raw.PandasNull(r.[PAYER])) AS [PAYER],
             clean.NormalizeText(raw.PandasNull(r.[ENCOUNTERCLASS])) AS [ENCOUNTERCLASS],
             clean.TextCode(raw.PandasNull(r.[CODE]),0) AS [CODE],
             clean.NormalizeText(raw.PandasNull(r.[DESCRIPTION])) AS [DESCRIPTION],
             TRY_CONVERT(decimal(19,2),clean.NormalizeText(raw.PandasNull(r.[BASE_ENCOUNTER_COST]))) AS [BASE_ENCOUNTER_COST],
             TRY_CONVERT(decimal(19,2),clean.NormalizeText(raw.PandasNull(r.[TOTAL_CLAIM_COST]))) AS [TOTAL_CLAIM_COST],
             TRY_CONVERT(decimal(19,2),clean.NormalizeText(raw.PandasNull(r.[PAYER_COVERAGE]))) AS [PAYER_COVERAGE],
             clean.TextCode(raw.PandasNull(r.[REASONCODE]),0) AS [REASONCODE],
             clean.NormalizeText(raw.PandasNull(r.[REASONDESCRIPTION])) AS [REASONDESCRIPTION],
             raw.PandasNull(r.[START]) AS [Raw_START],
             raw.PandasNull(r.[STOP]) AS [Raw_STOP],
             raw.PandasNull(r.[BASE_ENCOUNTER_COST]) AS [Raw_BASE_ENCOUNTER_COST],
             raw.PandasNull(r.[TOTAL_CLAIM_COST]) AS [Raw_TOTAL_CLAIM_COST],
             raw.PandasNull(r.[PAYER_COVERAGE]) AS [Raw_PAYER_COVERAGE],
             o.SourceRow
      INTO #s_encounters
      FROM raw.encounters r
      OUTER APPLY (SELECT MIN(s.SourceRow) AS SourceRow FROM raw.SourceOrder s
                   WHERE s.Dataset=N'encounters' AND s.LookupKey=r.Id) o;

INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Conversion',N'encounters',v.CheckName,r.Id,v.Detail
      FROM #s_encounters AS r
      CROSS APPLY (VALUES
          (N'START',CASE WHEN r.[Raw_START] IS NOT NULL AND (r.[START] IS NULL) THEN 1 ELSE 0 END,r.[Raw_START]),
          (N'STOP',CASE WHEN r.[Raw_STOP] IS NOT NULL AND (r.[STOP] IS NULL) THEN 1 ELSE 0 END,r.[Raw_STOP]),
          (N'BASE_ENCOUNTER_COST',CASE WHEN r.[Raw_BASE_ENCOUNTER_COST] IS NOT NULL AND (r.[BASE_ENCOUNTER_COST] IS NULL OR TRY_CONVERT(decimal(38,12),clean.NormalizeText(r.[Raw_BASE_ENCOUNTER_COST]))<>r.[BASE_ENCOUNTER_COST]) THEN 1 ELSE 0 END,r.[Raw_BASE_ENCOUNTER_COST]),
          (N'TOTAL_CLAIM_COST',CASE WHEN r.[Raw_TOTAL_CLAIM_COST] IS NOT NULL AND (r.[TOTAL_CLAIM_COST] IS NULL OR TRY_CONVERT(decimal(38,12),clean.NormalizeText(r.[Raw_TOTAL_CLAIM_COST]))<>r.[TOTAL_CLAIM_COST]) THEN 1 ELSE 0 END,r.[Raw_TOTAL_CLAIM_COST]),
          (N'PAYER_COVERAGE',CASE WHEN r.[Raw_PAYER_COVERAGE] IS NOT NULL AND (r.[PAYER_COVERAGE] IS NULL OR TRY_CONVERT(decimal(38,12),clean.NormalizeText(r.[Raw_PAYER_COVERAGE]))<>r.[PAYER_COVERAGE]) THEN 1 ELSE 0 END,r.[Raw_PAYER_COVERAGE])) v(CheckName,Failed,Detail)
      WHERE v.Failed=1;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Conversion',N'encounters',n.CheckName,COUNT_BIG(f.CheckName),'Critical'
      FROM (VALUES (N'START'), (N'STOP'), (N'BASE_ENCOUNTER_COST'), (N'TOTAL_CLAIM_COST'), (N'PAYER_COVERAGE')) n(CheckName)
      LEFT JOIN @flagged f ON f.Phase='Conversion' AND f.Dataset=N'encounters' AND f.CheckName=n.CheckName
      GROUP BY n.CheckName;

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'Raw',N'encounters',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM raw.encounters r
      CROSS APPLY (VALUES (N'Id',raw.PandasNull(r.[Id])), (N'START',raw.PandasNull(r.[START])), (N'STOP',raw.PandasNull(r.[STOP])), (N'PATIENT',raw.PandasNull(r.[PATIENT])), (N'ORGANIZATION',raw.PandasNull(r.[ORGANIZATION])), (N'PAYER',raw.PandasNull(r.[PAYER])), (N'ENCOUNTERCLASS',raw.PandasNull(r.[ENCOUNTERCLASS])), (N'CODE',raw.PandasNull(r.[CODE])), (N'DESCRIPTION',raw.PandasNull(r.[DESCRIPTION])), (N'BASE_ENCOUNTER_COST',raw.PandasNull(r.[BASE_ENCOUNTER_COST])), (N'TOTAL_CLAIM_COST',raw.PandasNull(r.[TOTAL_CLAIM_COST])), (N'PAYER_COVERAGE',raw.PandasNull(r.[PAYER_COVERAGE])), (N'REASONCODE',raw.PandasNull(r.[REASONCODE])), (N'REASONDESCRIPTION',raw.PandasNull(r.[REASONDESCRIPTION]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

INSERT @summary (Dataset,RowsBefore,ColumnCount,MissingBefore,RawDuplicates,RowsAfter,MissingAfter)
      SELECT N'encounters',COUNT_BIG(*),14,
             COALESCE((SELECT SUM(MissingCount) FROM @missing WHERE Phase='Raw' AND Dataset=N'encounters'),0),
             COALESCE((SELECT SUM(DupCount-1) FROM (SELECT COUNT_BIG(*) AS DupCount FROM raw.encounters
                 GROUP BY CONVERT(varbinary(max),raw.PandasNull([Id])), CONVERT(varbinary(max),raw.PandasNull([START])), CONVERT(varbinary(max),raw.PandasNull([STOP])), CONVERT(varbinary(max),raw.PandasNull([PATIENT])), CONVERT(varbinary(max),raw.PandasNull([ORGANIZATION])), CONVERT(varbinary(max),raw.PandasNull([PAYER])), CONVERT(varbinary(max),raw.PandasNull([ENCOUNTERCLASS])), CONVERT(varbinary(max),raw.PandasNull([CODE])), CONVERT(varbinary(max),raw.PandasNull([DESCRIPTION])), CONVERT(varbinary(max),raw.PandasNull([BASE_ENCOUNTER_COST])), CONVERT(varbinary(max),raw.PandasNull([TOTAL_CLAIM_COST])), CONVERT(varbinary(max),raw.PandasNull([PAYER_COVERAGE])), CONVERT(varbinary(max),raw.PandasNull([REASONCODE])), CONVERT(varbinary(max),raw.PandasNull([REASONDESCRIPTION]))) d),0),0,0
      FROM raw.encounters;

-- Stage procedures and retain unconverted inputs for diagnostics.

SELECT clean.UtcDateTime(raw.PandasNull(r.[START])) AS [START],
             clean.UtcDateTime(raw.PandasNull(r.[STOP])) AS [STOP],
             clean.NormalizeText(raw.PandasNull(r.[PATIENT])) AS [PATIENT],
             clean.NormalizeText(raw.PandasNull(r.[ENCOUNTER])) AS [ENCOUNTER],
             clean.TextCode(raw.PandasNull(r.[CODE]),0) AS [CODE],
             clean.NormalizeText(raw.PandasNull(r.[DESCRIPTION])) AS [DESCRIPTION],
             TRY_CONVERT(decimal(19,2),clean.NormalizeText(raw.PandasNull(r.[BASE_COST]))) AS [BASE_COST],
             clean.TextCode(raw.PandasNull(r.[REASONCODE]),0) AS [REASONCODE],
             clean.NormalizeText(raw.PandasNull(r.[REASONDESCRIPTION])) AS [REASONDESCRIPTION],
             raw.PandasNull(r.[START]) AS [Raw_START],
             raw.PandasNull(r.[STOP]) AS [Raw_STOP],
             raw.PandasNull(r.[BASE_COST]) AS [Raw_BASE_COST],
             o.SourceRow
      INTO #s_procedures
      FROM raw.procedures r
      OUTER APPLY (SELECT MIN(s.SourceRow) AS SourceRow FROM raw.SourceOrder s
                   WHERE s.Dataset=N'procedures' AND s.LookupKey=CONCAT(r.[START],N',',r.[STOP],N',',r.PATIENT,N',',r.ENCOUNTER,N',',r.CODE)) o;

INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Conversion',N'procedures',v.CheckName,COALESCE(CONVERT(nvarchar(40),r.SourceRow),CONCAT(r.ENCOUNTER,N'/',r.CODE)),v.Detail
      FROM #s_procedures AS r
      CROSS APPLY (VALUES
          (N'START',CASE WHEN r.[Raw_START] IS NOT NULL AND (r.[START] IS NULL) THEN 1 ELSE 0 END,r.[Raw_START]),
          (N'STOP',CASE WHEN r.[Raw_STOP] IS NOT NULL AND (r.[STOP] IS NULL) THEN 1 ELSE 0 END,r.[Raw_STOP]),
          (N'BASE_COST',CASE WHEN r.[Raw_BASE_COST] IS NOT NULL AND (r.[BASE_COST] IS NULL OR TRY_CONVERT(decimal(38,12),clean.NormalizeText(r.[Raw_BASE_COST]))<>r.[BASE_COST]) THEN 1 ELSE 0 END,r.[Raw_BASE_COST])) v(CheckName,Failed,Detail)
      WHERE v.Failed=1;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Conversion',N'procedures',n.CheckName,COUNT_BIG(f.CheckName),'Critical'
      FROM (VALUES (N'START'), (N'STOP'), (N'BASE_COST')) n(CheckName)
      LEFT JOIN @flagged f ON f.Phase='Conversion' AND f.Dataset=N'procedures' AND f.CheckName=n.CheckName
      GROUP BY n.CheckName;

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'Raw',N'procedures',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM raw.procedures r
      CROSS APPLY (VALUES (N'START',raw.PandasNull(r.[START])), (N'STOP',raw.PandasNull(r.[STOP])), (N'PATIENT',raw.PandasNull(r.[PATIENT])), (N'ENCOUNTER',raw.PandasNull(r.[ENCOUNTER])), (N'CODE',raw.PandasNull(r.[CODE])), (N'DESCRIPTION',raw.PandasNull(r.[DESCRIPTION])), (N'BASE_COST',raw.PandasNull(r.[BASE_COST])), (N'REASONCODE',raw.PandasNull(r.[REASONCODE])), (N'REASONDESCRIPTION',raw.PandasNull(r.[REASONDESCRIPTION]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

INSERT @summary (Dataset,RowsBefore,ColumnCount,MissingBefore,RawDuplicates,RowsAfter,MissingAfter)
      SELECT N'procedures',COUNT_BIG(*),9,
             COALESCE((SELECT SUM(MissingCount) FROM @missing WHERE Phase='Raw' AND Dataset=N'procedures'),0),
             COALESCE((SELECT SUM(DupCount-1) FROM (SELECT COUNT_BIG(*) AS DupCount FROM raw.procedures
                 GROUP BY CONVERT(varbinary(max),raw.PandasNull([START])), CONVERT(varbinary(max),raw.PandasNull([STOP])), CONVERT(varbinary(max),raw.PandasNull([PATIENT])), CONVERT(varbinary(max),raw.PandasNull([ENCOUNTER])), CONVERT(varbinary(max),raw.PandasNull([CODE])), CONVERT(varbinary(max),raw.PandasNull([DESCRIPTION])), CONVERT(varbinary(max),raw.PandasNull([BASE_COST])), CONVERT(varbinary(max),raw.PandasNull([REASONCODE])), CONVERT(varbinary(max),raw.PandasNull([REASONDESCRIPTION]))) d),0),0,0
      FROM raw.procedures;

-- Stage payers and retain unconverted inputs for diagnostics.

SELECT clean.NormalizeText(raw.PandasNull(r.[Id])) AS [Id],
             clean.NormalizeText(raw.PandasNull(r.[NAME])) AS [NAME],
             clean.NormalizeText(raw.PandasNull(r.[ADDRESS])) AS [ADDRESS],
             clean.NormalizeText(raw.PandasNull(r.[CITY])) AS [CITY],
             clean.NormalizeText(raw.PandasNull(r.[STATE_HEADQUARTERED])) AS [STATE_HEADQUARTERED],
             clean.TextCode(raw.PandasNull(r.[ZIP]),5) AS [ZIP],
             clean.NormalizeText(raw.PandasNull(r.[PHONE])) AS [PHONE]
      INTO #s_payers
      FROM raw.payers r;

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'Raw',N'payers',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM raw.payers r
      CROSS APPLY (VALUES (N'Id',raw.PandasNull(r.[Id])), (N'NAME',raw.PandasNull(r.[NAME])), (N'ADDRESS',raw.PandasNull(r.[ADDRESS])), (N'CITY',raw.PandasNull(r.[CITY])), (N'STATE_HEADQUARTERED',raw.PandasNull(r.[STATE_HEADQUARTERED])), (N'ZIP',raw.PandasNull(r.[ZIP])), (N'PHONE',raw.PandasNull(r.[PHONE]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

INSERT @summary (Dataset,RowsBefore,ColumnCount,MissingBefore,RawDuplicates,RowsAfter,MissingAfter)
      SELECT N'payers',COUNT_BIG(*),7,
             COALESCE((SELECT SUM(MissingCount) FROM @missing WHERE Phase='Raw' AND Dataset=N'payers'),0),
             COALESCE((SELECT SUM(DupCount-1) FROM (SELECT COUNT_BIG(*) AS DupCount FROM raw.payers
                 GROUP BY CONVERT(varbinary(max),raw.PandasNull([Id])), CONVERT(varbinary(max),raw.PandasNull([NAME])), CONVERT(varbinary(max),raw.PandasNull([ADDRESS])), CONVERT(varbinary(max),raw.PandasNull([CITY])), CONVERT(varbinary(max),raw.PandasNull([STATE_HEADQUARTERED])), CONVERT(varbinary(max),raw.PandasNull([ZIP])), CONVERT(varbinary(max),raw.PandasNull([PHONE]))) d),0),0,0
      FROM raw.payers;

-- Stage organizations and retain unconverted inputs for diagnostics.

SELECT clean.NormalizeText(raw.PandasNull(r.[Id])) AS [Id],
             clean.NormalizeText(raw.PandasNull(r.[NAME])) AS [NAME],
             clean.NormalizeText(raw.PandasNull(r.[ADDRESS])) AS [ADDRESS],
             clean.NormalizeText(raw.PandasNull(r.[CITY])) AS [CITY],
             clean.NormalizeText(raw.PandasNull(r.[STATE])) AS [STATE],
             clean.TextCode(raw.PandasNull(r.[ZIP]),5) AS [ZIP],
             TRY_CONVERT(float,clean.NormalizeText(raw.PandasNull(r.[LAT]))) AS [LAT],
             TRY_CONVERT(float,clean.NormalizeText(raw.PandasNull(r.[LON]))) AS [LON],
             raw.PandasNull(r.[LAT]) AS [Raw_LAT],
             raw.PandasNull(r.[LON]) AS [Raw_LON]
      INTO #s_organizations
      FROM raw.organizations r;

INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Conversion',N'organizations',v.CheckName,r.Id,v.Detail
      FROM #s_organizations AS r
      CROSS APPLY (VALUES
          (N'LAT',CASE WHEN r.[Raw_LAT] IS NOT NULL AND (r.[LAT] IS NULL) THEN 1 ELSE 0 END,r.[Raw_LAT]),
          (N'LON',CASE WHEN r.[Raw_LON] IS NOT NULL AND (r.[LON] IS NULL) THEN 1 ELSE 0 END,r.[Raw_LON])) v(CheckName,Failed,Detail)
      WHERE v.Failed=1;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Conversion',N'organizations',n.CheckName,COUNT_BIG(f.CheckName),'Critical'
      FROM (VALUES (N'LAT'), (N'LON')) n(CheckName)
      LEFT JOIN @flagged f ON f.Phase='Conversion' AND f.Dataset=N'organizations' AND f.CheckName=n.CheckName
      GROUP BY n.CheckName;

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'Raw',N'organizations',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM raw.organizations r
      CROSS APPLY (VALUES (N'Id',raw.PandasNull(r.[Id])), (N'NAME',raw.PandasNull(r.[NAME])), (N'ADDRESS',raw.PandasNull(r.[ADDRESS])), (N'CITY',raw.PandasNull(r.[CITY])), (N'STATE',raw.PandasNull(r.[STATE])), (N'ZIP',raw.PandasNull(r.[ZIP])), (N'LAT',raw.PandasNull(r.[LAT])), (N'LON',raw.PandasNull(r.[LON]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

INSERT @summary (Dataset,RowsBefore,ColumnCount,MissingBefore,RawDuplicates,RowsAfter,MissingAfter)
      SELECT N'organizations',COUNT_BIG(*),8,
             COALESCE((SELECT SUM(MissingCount) FROM @missing WHERE Phase='Raw' AND Dataset=N'organizations'),0),
             COALESCE((SELECT SUM(DupCount-1) FROM (SELECT COUNT_BIG(*) AS DupCount FROM raw.organizations
                 GROUP BY CONVERT(varbinary(max),raw.PandasNull([Id])), CONVERT(varbinary(max),raw.PandasNull([NAME])), CONVERT(varbinary(max),raw.PandasNull([ADDRESS])), CONVERT(varbinary(max),raw.PandasNull([CITY])), CONVERT(varbinary(max),raw.PandasNull([STATE])), CONVERT(varbinary(max),raw.PandasNull([ZIP])), CONVERT(varbinary(max),raw.PandasNull([LAT])), CONVERT(varbinary(max),raw.PandasNull([LON]))) d),0),0,0
      FROM raw.organizations;

IF EXISTS (SELECT 1 FROM @checks WHERE Phase=@phase AND Severity='Critical' AND IssueCount>0)
          THROW 50013,'Data conversion failed. Check the Conversion results and input values.',1;

-- Title case and category validation run after text normalization.
      UPDATE #s_patients SET CITY=clean.TitleText(CITY),[STATE]=clean.TitleText([STATE]),
          COUNTY=clean.TitleText(COUNTY),RACE=clean.TitleText(RACE);
      UPDATE #s_organizations SET CITY=clean.TitleText(CITY),[STATE]=clean.TitleText([STATE]);
      UPDATE #s_payers SET CITY=clean.TitleText(CITY),[NAME]=CASE WHEN [NAME]=N'NO_INSURANCE' THEN N'No Insurance' ELSE [NAME] END;

      SET @phase='Category';
      DECLARE @map table (Field sysname, InputValue nvarchar(30) COLLATE Latin1_General_100_BIN2,
                          OutputValue nvarchar(30), PRIMARY KEY(Field,InputValue));
      INSERT @map (Field,InputValue,OutputValue) VALUES
          (N'GENDER',N'M',N'Male'),(N'GENDER',N'F',N'Female'),(N'GENDER',N'Male',N'Male'),(N'GENDER',N'Female',N'Female'),
          (N'MARITAL',N'M',N'Married'),(N'MARITAL',N'S',N'Single'),(N'MARITAL',N'Married',N'Married'),
          (N'MARITAL',N'Single',N'Single'),(N'MARITAL',N'Unknown',N'Unknown'),
          (N'ETHNICITY',N'hispanic',N'Hispanic'),(N'ETHNICITY',N'nonhispanic',N'Non-Hispanic'),
          (N'ETHNICITY',N'Hispanic',N'Hispanic'),(N'ETHNICITY',N'Non-Hispanic',N'Non-Hispanic'),
          (N'ENCOUNTERCLASS',N'ambulatory',N'Ambulatory'),(N'ENCOUNTERCLASS',N'emergency',N'Emergency'),
          (N'ENCOUNTERCLASS',N'inpatient',N'Inpatient'),(N'ENCOUNTERCLASS',N'outpatient',N'Outpatient'),
          (N'ENCOUNTERCLASS',N'urgentcare',N'Urgent Care'),(N'ENCOUNTERCLASS',N'wellness',N'Wellness'),
          (N'ENCOUNTERCLASS',N'Ambulatory',N'Ambulatory'),(N'ENCOUNTERCLASS',N'Emergency',N'Emergency'),
          (N'ENCOUNTERCLASS',N'Inpatient',N'Inpatient'),(N'ENCOUNTERCLASS',N'Outpatient',N'Outpatient'),
          (N'ENCOUNTERCLASS',N'Urgent Care',N'Urgent Care'),(N'ENCOUNTERCLASS',N'Wellness',N'Wellness');
      INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Category',N'patients',v.Field,p.Id,v.Value
      FROM #s_patients p CROSS APPLY (VALUES(N'GENDER',p.GENDER),(N'MARITAL',p.MARITAL),(N'ETHNICITY',p.ETHNICITY)) v(Field,Value)
      WHERE v.Value IS NOT NULL AND NOT EXISTS (SELECT 1 FROM @map m WHERE m.Field=v.Field AND m.InputValue=v.Value);
      INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Category',N'encounters',N'ENCOUNTERCLASS',e.Id,e.ENCOUNTERCLASS
      FROM #s_encounters e
      WHERE e.ENCOUNTERCLASS IS NOT NULL
        AND NOT EXISTS (SELECT 1 FROM @map m WHERE m.Field=N'ENCOUNTERCLASS' AND m.InputValue=e.ENCOUNTERCLASS);
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Category',n.Dataset,n.Field,COUNT_BIG(f.CheckName),'Critical'
      FROM (VALUES(N'patients',N'GENDER'),(N'patients',N'MARITAL'),(N'patients',N'ETHNICITY'),
                  (N'encounters',N'ENCOUNTERCLASS')) n(Dataset,Field)
      LEFT JOIN @flagged f ON f.Phase='Category' AND f.Dataset=n.Dataset AND f.CheckName=n.Field
      GROUP BY n.Dataset,n.Field;
      IF EXISTS (SELECT 1 FROM @checks WHERE Phase='Category' AND IssueCount>0)
          THROW 50016,'Unexpected category. Inspect the Category report.',1;
      UPDATE p SET GENDER=g.OutputValue,MARITAL=m.OutputValue,ETHNICITY=e.OutputValue
      FROM #s_patients p
      LEFT JOIN @map g ON g.Field=N'GENDER' AND g.InputValue=p.GENDER
      LEFT JOIN @map m ON m.Field=N'MARITAL' AND m.InputValue=p.MARITAL
      LEFT JOIN @map e ON e.Field=N'ETHNICITY' AND e.InputValue=p.ETHNICITY;
      UPDATE e SET ENCOUNTERCLASS=m.OutputValue
      FROM #s_encounters e LEFT JOIN @map m ON m.Field=N'ENCOUNTERCLASS' AND m.InputValue=e.ENCOUNTERCLASS;

      -- Capture optional nulls before treatment and fill only missing marital status.

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'BeforeTreatment',N'patients',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM #s_patients r
      CROSS APPLY (VALUES (N'Id',CONVERT(nvarchar(max),r.[Id])), (N'BIRTHDATE',CONVERT(nvarchar(max),r.[BIRTHDATE])), (N'DEATHDATE',CONVERT(nvarchar(max),r.[DEATHDATE])), (N'PREFIX',CONVERT(nvarchar(max),r.[PREFIX])), (N'FIRST',CONVERT(nvarchar(max),r.[FIRST])), (N'LAST',CONVERT(nvarchar(max),r.[LAST])), (N'SUFFIX',CONVERT(nvarchar(max),r.[SUFFIX])), (N'MAIDEN',CONVERT(nvarchar(max),r.[MAIDEN])), (N'MARITAL',CONVERT(nvarchar(max),r.[MARITAL])), (N'RACE',CONVERT(nvarchar(max),r.[RACE])), (N'ETHNICITY',CONVERT(nvarchar(max),r.[ETHNICITY])), (N'GENDER',CONVERT(nvarchar(max),r.[GENDER])), (N'BIRTHPLACE',CONVERT(nvarchar(max),r.[BIRTHPLACE])), (N'ADDRESS',CONVERT(nvarchar(max),r.[ADDRESS])), (N'CITY',CONVERT(nvarchar(max),r.[CITY])), (N'STATE',CONVERT(nvarchar(max),r.[STATE])), (N'COUNTY',CONVERT(nvarchar(max),r.[COUNTY])), (N'ZIP',CONVERT(nvarchar(max),r.[ZIP])), (N'LAT',CONVERT(nvarchar(max),r.[LAT])), (N'LON',CONVERT(nvarchar(max),r.[LON]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'BeforeTreatment',N'encounters',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM #s_encounters r
      CROSS APPLY (VALUES (N'Id',CONVERT(nvarchar(max),r.[Id])), (N'START',CONVERT(nvarchar(max),r.[START])), (N'STOP',CONVERT(nvarchar(max),r.[STOP])), (N'PATIENT',CONVERT(nvarchar(max),r.[PATIENT])), (N'ORGANIZATION',CONVERT(nvarchar(max),r.[ORGANIZATION])), (N'PAYER',CONVERT(nvarchar(max),r.[PAYER])), (N'ENCOUNTERCLASS',CONVERT(nvarchar(max),r.[ENCOUNTERCLASS])), (N'CODE',CONVERT(nvarchar(max),r.[CODE])), (N'DESCRIPTION',CONVERT(nvarchar(max),r.[DESCRIPTION])), (N'BASE_ENCOUNTER_COST',CONVERT(nvarchar(max),r.[BASE_ENCOUNTER_COST])), (N'TOTAL_CLAIM_COST',CONVERT(nvarchar(max),r.[TOTAL_CLAIM_COST])), (N'PAYER_COVERAGE',CONVERT(nvarchar(max),r.[PAYER_COVERAGE])), (N'REASONCODE',CONVERT(nvarchar(max),r.[REASONCODE])), (N'REASONDESCRIPTION',CONVERT(nvarchar(max),r.[REASONDESCRIPTION]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'BeforeTreatment',N'procedures',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM #s_procedures r
      CROSS APPLY (VALUES (N'START',CONVERT(nvarchar(max),r.[START])), (N'STOP',CONVERT(nvarchar(max),r.[STOP])), (N'PATIENT',CONVERT(nvarchar(max),r.[PATIENT])), (N'ENCOUNTER',CONVERT(nvarchar(max),r.[ENCOUNTER])), (N'CODE',CONVERT(nvarchar(max),r.[CODE])), (N'DESCRIPTION',CONVERT(nvarchar(max),r.[DESCRIPTION])), (N'BASE_COST',CONVERT(nvarchar(max),r.[BASE_COST])), (N'REASONCODE',CONVERT(nvarchar(max),r.[REASONCODE])), (N'REASONDESCRIPTION',CONVERT(nvarchar(max),r.[REASONDESCRIPTION]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'BeforeTreatment',N'payers',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM #s_payers r
      CROSS APPLY (VALUES (N'Id',CONVERT(nvarchar(max),r.[Id])), (N'NAME',CONVERT(nvarchar(max),r.[NAME])), (N'ADDRESS',CONVERT(nvarchar(max),r.[ADDRESS])), (N'CITY',CONVERT(nvarchar(max),r.[CITY])), (N'STATE_HEADQUARTERED',CONVERT(nvarchar(max),r.[STATE_HEADQUARTERED])), (N'ZIP',CONVERT(nvarchar(max),r.[ZIP])), (N'PHONE',CONVERT(nvarchar(max),r.[PHONE]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'BeforeTreatment',N'organizations',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM #s_organizations r
      CROSS APPLY (VALUES (N'Id',CONVERT(nvarchar(max),r.[Id])), (N'NAME',CONVERT(nvarchar(max),r.[NAME])), (N'ADDRESS',CONVERT(nvarchar(max),r.[ADDRESS])), (N'CITY',CONVERT(nvarchar(max),r.[CITY])), (N'STATE',CONVERT(nvarchar(max),r.[STATE])), (N'ZIP',CONVERT(nvarchar(max),r.[ZIP])), (N'LAT',CONVERT(nvarchar(max),r.[LAT])), (N'LON',CONVERT(nvarchar(max),r.[LON]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

UPDATE #s_patients SET MARITAL=N'Unknown' WHERE MARITAL IS NULL;

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'AfterTreatment',N'patients',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM #s_patients r
      CROSS APPLY (VALUES (N'Id',CONVERT(nvarchar(max),r.[Id])), (N'BIRTHDATE',CONVERT(nvarchar(max),r.[BIRTHDATE])), (N'DEATHDATE',CONVERT(nvarchar(max),r.[DEATHDATE])), (N'PREFIX',CONVERT(nvarchar(max),r.[PREFIX])), (N'FIRST',CONVERT(nvarchar(max),r.[FIRST])), (N'LAST',CONVERT(nvarchar(max),r.[LAST])), (N'SUFFIX',CONVERT(nvarchar(max),r.[SUFFIX])), (N'MAIDEN',CONVERT(nvarchar(max),r.[MAIDEN])), (N'MARITAL',CONVERT(nvarchar(max),r.[MARITAL])), (N'RACE',CONVERT(nvarchar(max),r.[RACE])), (N'ETHNICITY',CONVERT(nvarchar(max),r.[ETHNICITY])), (N'GENDER',CONVERT(nvarchar(max),r.[GENDER])), (N'BIRTHPLACE',CONVERT(nvarchar(max),r.[BIRTHPLACE])), (N'ADDRESS',CONVERT(nvarchar(max),r.[ADDRESS])), (N'CITY',CONVERT(nvarchar(max),r.[CITY])), (N'STATE',CONVERT(nvarchar(max),r.[STATE])), (N'COUNTY',CONVERT(nvarchar(max),r.[COUNTY])), (N'ZIP',CONVERT(nvarchar(max),r.[ZIP])), (N'LAT',CONVERT(nvarchar(max),r.[LAT])), (N'LON',CONVERT(nvarchar(max),r.[LON]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'AfterTreatment',N'encounters',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM #s_encounters r
      CROSS APPLY (VALUES (N'Id',CONVERT(nvarchar(max),r.[Id])), (N'START',CONVERT(nvarchar(max),r.[START])), (N'STOP',CONVERT(nvarchar(max),r.[STOP])), (N'PATIENT',CONVERT(nvarchar(max),r.[PATIENT])), (N'ORGANIZATION',CONVERT(nvarchar(max),r.[ORGANIZATION])), (N'PAYER',CONVERT(nvarchar(max),r.[PAYER])), (N'ENCOUNTERCLASS',CONVERT(nvarchar(max),r.[ENCOUNTERCLASS])), (N'CODE',CONVERT(nvarchar(max),r.[CODE])), (N'DESCRIPTION',CONVERT(nvarchar(max),r.[DESCRIPTION])), (N'BASE_ENCOUNTER_COST',CONVERT(nvarchar(max),r.[BASE_ENCOUNTER_COST])), (N'TOTAL_CLAIM_COST',CONVERT(nvarchar(max),r.[TOTAL_CLAIM_COST])), (N'PAYER_COVERAGE',CONVERT(nvarchar(max),r.[PAYER_COVERAGE])), (N'REASONCODE',CONVERT(nvarchar(max),r.[REASONCODE])), (N'REASONDESCRIPTION',CONVERT(nvarchar(max),r.[REASONDESCRIPTION]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'AfterTreatment',N'procedures',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM #s_procedures r
      CROSS APPLY (VALUES (N'START',CONVERT(nvarchar(max),r.[START])), (N'STOP',CONVERT(nvarchar(max),r.[STOP])), (N'PATIENT',CONVERT(nvarchar(max),r.[PATIENT])), (N'ENCOUNTER',CONVERT(nvarchar(max),r.[ENCOUNTER])), (N'CODE',CONVERT(nvarchar(max),r.[CODE])), (N'DESCRIPTION',CONVERT(nvarchar(max),r.[DESCRIPTION])), (N'BASE_COST',CONVERT(nvarchar(max),r.[BASE_COST])), (N'REASONCODE',CONVERT(nvarchar(max),r.[REASONCODE])), (N'REASONDESCRIPTION',CONVERT(nvarchar(max),r.[REASONDESCRIPTION]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'AfterTreatment',N'payers',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM #s_payers r
      CROSS APPLY (VALUES (N'Id',CONVERT(nvarchar(max),r.[Id])), (N'NAME',CONVERT(nvarchar(max),r.[NAME])), (N'ADDRESS',CONVERT(nvarchar(max),r.[ADDRESS])), (N'CITY',CONVERT(nvarchar(max),r.[CITY])), (N'STATE_HEADQUARTERED',CONVERT(nvarchar(max),r.[STATE_HEADQUARTERED])), (N'ZIP',CONVERT(nvarchar(max),r.[ZIP])), (N'PHONE',CONVERT(nvarchar(max),r.[PHONE]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'AfterTreatment',N'organizations',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM #s_organizations r
      CROSS APPLY (VALUES (N'Id',CONVERT(nvarchar(max),r.[Id])), (N'NAME',CONVERT(nvarchar(max),r.[NAME])), (N'ADDRESS',CONVERT(nvarchar(max),r.[ADDRESS])), (N'CITY',CONVERT(nvarchar(max),r.[CITY])), (N'STATE',CONVERT(nvarchar(max),r.[STATE])), (N'ZIP',CONVERT(nvarchar(max),r.[ZIP])), (N'LAT',CONVERT(nvarchar(max),r.[LAT])), (N'LON',CONVERT(nvarchar(max),r.[LON]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

-- Count exact duplicates before testing duplicate keys, then missing keys.
      SET @phase='Duplicate';

SELECT [Id], [BIRTHDATE], [DEATHDATE], [PREFIX], [FIRST], [LAST], [SUFFIX], [MAIDEN], [MARITAL], [RACE], [ETHNICITY], [GENDER], [BIRTHPLACE], [ADDRESS], [CITY], [STATE], [COUNTY], [ZIP], [LAT], [LON],
             ROW_NUMBER() OVER(PARTITION BY [Id], [BIRTHDATE], [DEATHDATE], [PREFIX], [FIRST], [LAST], [SUFFIX], [MAIDEN], [MARITAL], [RACE], [ETHNICITY], [GENDER], [BIRTHPLACE], [ADDRESS], [CITY], [STATE], [COUNTY], [ZIP], [LAT], [LON] ORDER BY (SELECT NULL)) AS ExactRank
             ,COUNT_BIG(*) OVER(PARTITION BY Id) AS KeyCount
      INTO #d_patients FROM #s_patients;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Duplicate',N'patients',N'Exact Duplicates',COUNT_BIG(*),'Information'
      FROM #d_patients WHERE ExactRank>1;

INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Duplicate',N'patients',v.CheckName,r.Id,v.Detail
      FROM #d_patients AS r
      CROSS APPLY (VALUES
          (N'Rows With Duplicate Keys',CASE WHEN r.KeyCount>1 THEN 1 ELSE 0 END,CONCAT(N'Rows sharing key: ',r.KeyCount)),
          (N'Missing Primary Keys',CASE WHEN r.Id IS NULL THEN 1 ELSE 0 END,CONVERT(nvarchar(max),NULL))) v(CheckName,Failed,Detail)
      WHERE v.Failed=1;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Duplicate',N'patients',n.CheckName,COUNT_BIG(f.CheckName),'Critical'
      FROM (VALUES (N'Rows With Duplicate Keys'), (N'Missing Primary Keys')) n(CheckName)
      LEFT JOIN @flagged f ON f.Phase='Duplicate' AND f.Dataset=N'patients' AND f.CheckName=n.CheckName
      GROUP BY n.CheckName;

SELECT [Id], [START], [STOP], [PATIENT], [ORGANIZATION], [PAYER], [ENCOUNTERCLASS], [CODE], [DESCRIPTION], [BASE_ENCOUNTER_COST], [TOTAL_CLAIM_COST], [PAYER_COVERAGE], [REASONCODE], [REASONDESCRIPTION],SourceRow,
             ROW_NUMBER() OVER(PARTITION BY [Id], [START], [STOP], [PATIENT], [ORGANIZATION], [PAYER], [ENCOUNTERCLASS], [CODE], [DESCRIPTION], [BASE_ENCOUNTER_COST], [TOTAL_CLAIM_COST], [PAYER_COVERAGE], [REASONCODE], [REASONDESCRIPTION] ORDER BY CASE WHEN SourceRow IS NULL THEN 1 ELSE 0 END,SourceRow) AS ExactRank
             ,COUNT_BIG(*) OVER(PARTITION BY Id) AS KeyCount
      INTO #d_encounters FROM #s_encounters;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Duplicate',N'encounters',N'Exact Duplicates',COUNT_BIG(*),'Information'
      FROM #d_encounters WHERE ExactRank>1;

INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Duplicate',N'encounters',v.CheckName,r.Id,v.Detail
      FROM #d_encounters AS r
      CROSS APPLY (VALUES
          (N'Rows With Duplicate Keys',CASE WHEN r.KeyCount>1 THEN 1 ELSE 0 END,CONCAT(N'Rows sharing key: ',r.KeyCount)),
          (N'Missing Primary Keys',CASE WHEN r.Id IS NULL THEN 1 ELSE 0 END,CONVERT(nvarchar(max),NULL))) v(CheckName,Failed,Detail)
      WHERE v.Failed=1;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Duplicate',N'encounters',n.CheckName,COUNT_BIG(f.CheckName),'Critical'
      FROM (VALUES (N'Rows With Duplicate Keys'), (N'Missing Primary Keys')) n(CheckName)
      LEFT JOIN @flagged f ON f.Phase='Duplicate' AND f.Dataset=N'encounters' AND f.CheckName=n.CheckName
      GROUP BY n.CheckName;

SELECT [START], [STOP], [PATIENT], [ENCOUNTER], [CODE], [DESCRIPTION], [BASE_COST], [REASONCODE], [REASONDESCRIPTION],SourceRow,
             ROW_NUMBER() OVER(PARTITION BY [START], [STOP], [PATIENT], [ENCOUNTER], [CODE], [DESCRIPTION], [BASE_COST], [REASONCODE], [REASONDESCRIPTION] ORDER BY CASE WHEN SourceRow IS NULL THEN 1 ELSE 0 END,SourceRow) AS ExactRank
             
      INTO #d_procedures FROM #s_procedures;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Duplicate',N'procedures',N'Exact Duplicates',COUNT_BIG(*),'Information'
      FROM #d_procedures WHERE ExactRank>1;

SELECT [Id], [NAME], [ADDRESS], [CITY], [STATE_HEADQUARTERED], [ZIP], [PHONE],
             ROW_NUMBER() OVER(PARTITION BY [Id], [NAME], [ADDRESS], [CITY], [STATE_HEADQUARTERED], [ZIP], [PHONE] ORDER BY (SELECT NULL)) AS ExactRank
             ,COUNT_BIG(*) OVER(PARTITION BY Id) AS KeyCount
      INTO #d_payers FROM #s_payers;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Duplicate',N'payers',N'Exact Duplicates',COUNT_BIG(*),'Information'
      FROM #d_payers WHERE ExactRank>1;

INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Duplicate',N'payers',v.CheckName,r.Id,v.Detail
      FROM #d_payers AS r
      CROSS APPLY (VALUES
          (N'Rows With Duplicate Keys',CASE WHEN r.KeyCount>1 THEN 1 ELSE 0 END,CONCAT(N'Rows sharing key: ',r.KeyCount)),
          (N'Missing Primary Keys',CASE WHEN r.Id IS NULL THEN 1 ELSE 0 END,CONVERT(nvarchar(max),NULL))) v(CheckName,Failed,Detail)
      WHERE v.Failed=1;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Duplicate',N'payers',n.CheckName,COUNT_BIG(f.CheckName),'Critical'
      FROM (VALUES (N'Rows With Duplicate Keys'), (N'Missing Primary Keys')) n(CheckName)
      LEFT JOIN @flagged f ON f.Phase='Duplicate' AND f.Dataset=N'payers' AND f.CheckName=n.CheckName
      GROUP BY n.CheckName;

SELECT [Id], [NAME], [ADDRESS], [CITY], [STATE], [ZIP], [LAT], [LON],
             ROW_NUMBER() OVER(PARTITION BY [Id], [NAME], [ADDRESS], [CITY], [STATE], [ZIP], [LAT], [LON] ORDER BY (SELECT NULL)) AS ExactRank
             ,COUNT_BIG(*) OVER(PARTITION BY Id) AS KeyCount
      INTO #d_organizations FROM #s_organizations;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Duplicate',N'organizations',N'Exact Duplicates',COUNT_BIG(*),'Information'
      FROM #d_organizations WHERE ExactRank>1;

INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Duplicate',N'organizations',v.CheckName,r.Id,v.Detail
      FROM #d_organizations AS r
      CROSS APPLY (VALUES
          (N'Rows With Duplicate Keys',CASE WHEN r.KeyCount>1 THEN 1 ELSE 0 END,CONCAT(N'Rows sharing key: ',r.KeyCount)),
          (N'Missing Primary Keys',CASE WHEN r.Id IS NULL THEN 1 ELSE 0 END,CONVERT(nvarchar(max),NULL))) v(CheckName,Failed,Detail)
      WHERE v.Failed=1;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Duplicate',N'organizations',n.CheckName,COUNT_BIG(f.CheckName),'Critical'
      FROM (VALUES (N'Rows With Duplicate Keys'), (N'Missing Primary Keys')) n(CheckName)
      LEFT JOIN @flagged f ON f.Phase='Duplicate' AND f.Dataset=N'organizations' AND f.CheckName=n.CheckName
      GROUP BY n.CheckName;

IF EXISTS (SELECT 1 FROM @checks WHERE Phase='Duplicate' AND CheckName=N'Rows With Duplicate Keys' AND IssueCount>0)
          THROW 50014,'Duplicate source keys detected. Inspect the duplicate diagnostics.',1;
      IF EXISTS (SELECT 1 FROM @checks WHERE Phase='Duplicate' AND CheckName=N'Missing Primary Keys' AND IssueCount>0)
          THROW 50015,'Missing primary keys detected. Inspect the duplicate diagnostics.',1;

DELETE FROM #d_patients WHERE ExactRank>1;

DELETE FROM #d_encounters WHERE ExactRank>1;

DELETE FROM #d_procedures WHERE ExactRank>1;

DELETE FROM #d_payers WHERE ExactRank>1;

DELETE FROM #d_organizations WHERE ExactRank>1;

-- Validate references before clinical and financial quality checks.
      SET @phase='Integrity';
      INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Integrity',N'encounters',v.CheckName,e.Id,v.RelatedKey
      FROM #d_encounters e
      LEFT JOIN #d_patients p ON p.Id=e.PATIENT
      LEFT JOIN #d_payers y ON y.Id=e.PAYER
      LEFT JOIN #d_organizations o ON o.Id=e.ORGANIZATION
      CROSS APPLY (VALUES(N'Encounter_Patient',p.Id,e.PATIENT), (N'Encounter_Payer',y.Id,e.PAYER),
                        (N'Encounter_Organization',o.Id,e.ORGANIZATION)) v(CheckName,FoundKey,RelatedKey)
      WHERE v.FoundKey IS NULL;
      INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Integrity',N'procedures',v.CheckName,COALESCE(CONVERT(nvarchar(40),r.SourceRow),CONCAT(r.ENCOUNTER,N'/',r.CODE)),v.Detail
      FROM #d_procedures r
      LEFT JOIN #d_encounters e ON e.Id=r.ENCOUNTER
      LEFT JOIN #d_patients p ON p.Id=r.PATIENT
      CROSS APPLY (VALUES
          (N'Procedure_Patient',CASE WHEN p.Id IS NULL THEN 1 ELSE 0 END,r.PATIENT),
          (N'Procedure_Encounter',CASE WHEN e.Id IS NULL THEN 1 ELSE 0 END,r.ENCOUNTER),
          (N'Procedure_Patient_Mismatch',CASE WHEN e.PATIENT IS NOT NULL AND r.PATIENT<>e.PATIENT THEN 1 ELSE 0 END,
             CONCAT(N'Procedure patient ',r.PATIENT,N' / Encounter patient ',e.PATIENT))) v(CheckName,Failed,Detail)
      WHERE v.Failed=1;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Integrity',n.Dataset,n.CheckName,COUNT_BIG(f.CheckName),'Critical'
      FROM (VALUES (N'encounters',N'Encounter_Patient'),(N'encounters',N'Encounter_Payer'),
           (N'encounters',N'Encounter_Organization'),(N'procedures',N'Procedure_Patient'),
           (N'procedures',N'Procedure_Encounter'),(N'procedures',N'Procedure_Patient_Mismatch')) n(Dataset,CheckName)
      LEFT JOIN @flagged f ON f.Phase='Integrity' AND f.Dataset=n.Dataset AND f.CheckName=n.CheckName
      GROUP BY n.Dataset,n.CheckName;
      IF EXISTS (SELECT 1 FROM @checks WHERE Phase='Integrity' AND IssueCount>0)
          THROW 50017,'Referential integrity failed. Inspect the Integrity report.',1;

      -- Validate dates, money and coordinate bounds before feature engineering.
      SET @phase='Validation';

INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Validation',N'patients',v.CheckName,r.Id,v.Detail
      FROM #d_patients AS r
      CROSS APPLY (VALUES
          (N'Missing Birthdate',CASE WHEN r.BIRTHDATE IS NULL THEN 1 ELSE 0 END,(SELECT r.[BIRTHDATE], r.[DEATHDATE], r.[LAT], r.[LON] FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),
          (N'Death Before Birth',CASE WHEN r.DEATHDATE<r.BIRTHDATE THEN 1 ELSE 0 END,(SELECT r.[BIRTHDATE], r.[DEATHDATE], r.[LAT], r.[LON] FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),
          (N'Invalid Latitude',CASE WHEN r.LAT NOT BETWEEN -90 AND 90 THEN 1 ELSE 0 END,(SELECT r.[BIRTHDATE], r.[DEATHDATE], r.[LAT], r.[LON] FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),
          (N'Invalid Longitude',CASE WHEN r.LON NOT BETWEEN -180 AND 180 THEN 1 ELSE 0 END,(SELECT r.[BIRTHDATE], r.[DEATHDATE], r.[LAT], r.[LON] FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES))) v(CheckName,Failed,Detail)
      WHERE v.Failed=1;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Validation',N'patients',n.CheckName,COUNT_BIG(f.CheckName),'Critical'
      FROM (VALUES (N'Missing Birthdate'), (N'Death Before Birth'), (N'Invalid Latitude'), (N'Invalid Longitude')) n(CheckName)
      LEFT JOIN @flagged f ON f.Phase='Validation' AND f.Dataset=N'patients' AND f.CheckName=n.CheckName
      GROUP BY n.CheckName;

INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Validation',N'organizations',v.CheckName,r.Id,v.Detail
      FROM #d_organizations AS r
      CROSS APPLY (VALUES
          (N'Invalid Latitude',CASE WHEN r.LAT NOT BETWEEN -90 AND 90 THEN 1 ELSE 0 END,(SELECT r.[LAT], r.[LON] FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),
          (N'Invalid Longitude',CASE WHEN r.LON NOT BETWEEN -180 AND 180 THEN 1 ELSE 0 END,(SELECT r.[LAT], r.[LON] FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES))) v(CheckName,Failed,Detail)
      WHERE v.Failed=1;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Validation',N'organizations',n.CheckName,COUNT_BIG(f.CheckName),'Critical'
      FROM (VALUES (N'Invalid Latitude'), (N'Invalid Longitude')) n(CheckName)
      LEFT JOIN @flagged f ON f.Phase='Validation' AND f.Dataset=N'organizations' AND f.CheckName=n.CheckName
      GROUP BY n.CheckName;

INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Validation',N'encounters',v.CheckName,r.Id,v.Detail
      FROM #d_encounters AS r
      CROSS APPLY (VALUES
          (N'Missing Encounter Dates',CASE WHEN r.[START] IS NULL OR r.[STOP] IS NULL THEN 1 ELSE 0 END,(SELECT r.[START], r.[STOP], r.[BASE_ENCOUNTER_COST], r.[TOTAL_CLAIM_COST], r.[PAYER_COVERAGE] FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),
          (N'Encounter End Before Start',CASE WHEN r.[STOP]<r.[START] THEN 1 ELSE 0 END,(SELECT r.[START], r.[STOP], r.[BASE_ENCOUNTER_COST], r.[TOTAL_CLAIM_COST], r.[PAYER_COVERAGE] FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),
          (N'Missing Financial Values',CASE WHEN r.BASE_ENCOUNTER_COST IS NULL OR r.TOTAL_CLAIM_COST IS NULL OR r.PAYER_COVERAGE IS NULL THEN 1 ELSE 0 END,(SELECT r.[START], r.[STOP], r.[BASE_ENCOUNTER_COST], r.[TOTAL_CLAIM_COST], r.[PAYER_COVERAGE] FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),
          (N'Negative Financial Values',CASE WHEN r.BASE_ENCOUNTER_COST<0 OR r.TOTAL_CLAIM_COST<0 OR r.PAYER_COVERAGE<0 THEN 1 ELSE 0 END,(SELECT r.[START], r.[STOP], r.[BASE_ENCOUNTER_COST], r.[TOTAL_CLAIM_COST], r.[PAYER_COVERAGE] FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),
          (N'Coverage Exceeds Claim',CASE WHEN r.PAYER_COVERAGE>r.TOTAL_CLAIM_COST THEN 1 ELSE 0 END,(SELECT r.[START], r.[STOP], r.[BASE_ENCOUNTER_COST], r.[TOTAL_CLAIM_COST], r.[PAYER_COVERAGE] FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES))) v(CheckName,Failed,Detail)
      WHERE v.Failed=1;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Validation',N'encounters',n.CheckName,COUNT_BIG(f.CheckName),'Critical'
      FROM (VALUES (N'Missing Encounter Dates'), (N'Encounter End Before Start'), (N'Missing Financial Values'), (N'Negative Financial Values'), (N'Coverage Exceeds Claim')) n(CheckName)
      LEFT JOIN @flagged f ON f.Phase='Validation' AND f.Dataset=N'encounters' AND f.CheckName=n.CheckName
      GROUP BY n.CheckName;

INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Validation',N'procedures',v.CheckName,COALESCE(CONVERT(nvarchar(40),r.SourceRow),CONCAT(r.ENCOUNTER,N'/',r.CODE)),v.Detail
      FROM #d_procedures AS r
      CROSS APPLY (VALUES
          (N'Missing Procedure Dates',CASE WHEN r.[START] IS NULL OR r.[STOP] IS NULL THEN 1 ELSE 0 END,(SELECT r.[START], r.[STOP], r.[BASE_COST] FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),
          (N'Procedure End Before Start',CASE WHEN r.[STOP]<r.[START] THEN 1 ELSE 0 END,(SELECT r.[START], r.[STOP], r.[BASE_COST] FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),
          (N'Missing Procedure Cost',CASE WHEN r.BASE_COST IS NULL THEN 1 ELSE 0 END,(SELECT r.[START], r.[STOP], r.[BASE_COST] FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES)),
          (N'Negative Procedure Cost',CASE WHEN r.BASE_COST<0 THEN 1 ELSE 0 END,(SELECT r.[START], r.[STOP], r.[BASE_COST] FOR JSON PATH,WITHOUT_ARRAY_WRAPPER,INCLUDE_NULL_VALUES))) v(CheckName,Failed,Detail)
      WHERE v.Failed=1;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Validation',N'procedures',n.CheckName,COUNT_BIG(f.CheckName),'Critical'
      FROM (VALUES (N'Missing Procedure Dates'), (N'Procedure End Before Start'), (N'Missing Procedure Cost'), (N'Negative Procedure Cost')) n(CheckName)
      LEFT JOIN @flagged f ON f.Phase='Validation' AND f.Dataset=N'procedures' AND f.CheckName=n.CheckName
      GROUP BY n.CheckName;

IF EXISTS (SELECT 1 FROM @checks WHERE Phase=@phase AND Severity='Critical' AND IssueCount>0)
          THROW 50013,'Critical validation failed. Inspect the Validation report.',1;

-- Patients use age at death or the latest normalized encounter start date.
      SET @phase='Features';
      SELECT @minDate=CONVERT(date,MIN([START])),@reference=CONVERT(date,MAX([START])),
             @maxDate=CONVERT(date,MAX([STOP])) FROM #d_encounters;
      IF @reference IS NULL THROW 50018,'The encounter source is empty.',1;
      SELECT p.*,TRIM(CONCAT(p.[FIRST],N' ',p.[LAST])) AS FULL_NAME,
             CONVERT(bit,CASE WHEN p.DEATHDATE IS NULL THEN 0 ELSE 1 END) AS IS_DECEASED,
             a.AGE,CONVERT(bit,CASE WHEN a.AGE BETWEEN 0 AND 120 THEN 0 ELSE 1 END) AS FLAG_INVALID_AGE,
             clean.AgeGroup(a.AGE,200) AS AGE_GROUP
      INTO #f_patients
      FROM #d_patients p
      CROSS APPLY (VALUES(clean.CompletedYears(p.BIRTHDATE,COALESCE(p.DEATHDATE,CONVERT(datetime2(7),@reference))))) a(AGE);

      -- Aggregate procedures before joining them to the encounter grain.
      SELECT ENCOUNTER,COUNT_BIG(*) AS ProcedureCount INTO #ProcedureCounts FROM #d_procedures GROUP BY ENCOUNTER;
      SELECT e.Id,e.[START],e.[STOP],e.PATIENT,e.ORGANIZATION,e.PAYER,e.ENCOUNTERCLASS,e.CODE,e.[DESCRIPTION],
             e.BASE_ENCOUNTER_COST,e.TOTAL_CLAIM_COST,e.PAYER_COVERAGE,e.REASONCODE,e.REASONDESCRIPTION,
             COALESCE(e.SourceRow,9223372036854775807) AS SourceRow,
             CONVERT(date,e.[START]) AS ENCOUNTER_DATE,YEAR(e.[START]) AS [YEAR],MONTH(e.[START]) AS [MONTH],
             DATENAME(month,e.[START]) AS MONTH_NAME,DATENAME(weekday,e.[START]) AS DAY_OF_WEEK,
             DATEPART(hour,e.[START]) AS [HOUR],a.Minutes AS DURATION_MIN,
             y.[NAME] AS PAYER_NAME,CONVERT(bit,CASE WHEN y.[NAME]=N'No Insurance' THEN 0 ELSE 1 END) AS IS_INSURED,
             CONVERT(decimal(19,2),CASE WHEN e.TOTAL_CLAIM_COST>e.PAYER_COVERAGE THEN e.TOTAL_CLAIM_COST-e.PAYER_COVERAGE ELSE 0 END) AS PATIENT_PAYS,
             CONVERT(decimal(22,16),CONVERT(decimal(32,15),e.PAYER_COVERAGE)/NULLIF(e.TOTAL_CLAIM_COST,0)) AS COVERAGE_RATE,
             clean.CompletedYears(p.BIRTHDATE,e.[START]) AS AGE_AT_ENCOUNTER,
             COALESCE(pc.ProcedureCount,0) AS PROCEDURE_COUNT,
             CONVERT(bit,CASE WHEN e.[START]<p.BIRTHDATE THEN 1 ELSE 0 END) AS FLAG_BEFORE_BIRTH,
             CONVERT(bit,CASE WHEN e.[START]>p.DEATHDATE THEN 1 ELSE 0 END) AS FLAG_AFTER_DEATH,
             CONVERT(bit,CASE WHEN e.[STOP]<e.[START] THEN 1 ELSE 0 END) AS FLAG_INVALID_TIME,
             CONVERT(bit,CASE WHEN e.TOTAL_CLAIM_COST=0 THEN 1 ELSE 0 END) AS FLAG_ZERO_COST,
             CONVERT(bit,CASE WHEN e.BASE_ENCOUNTER_COST<0 OR e.TOTAL_CLAIM_COST<0 OR e.PAYER_COVERAGE<0 THEN 1 ELSE 0 END) AS FLAG_NEGATIVE_COST,
             CONVERT(bit,CASE WHEN e.PAYER_COVERAGE>e.TOTAL_CLAIM_COST THEN 1 ELSE 0 END) AS FLAG_COVERAGE_GT_COST,
             CONVERT(bit,0) AS FLAG_COST_OUTLIER,
             CONVERT(bit,CASE WHEN DATEDIFF_BIG(microsecond,e.[START],e.[STOP])>7776000000000
                OR (DATEDIFF_BIG(microsecond,e.[START],e.[STOP])=7776000000000
                    AND DATEPART(nanosecond,e.[STOP])%1000>DATEPART(nanosecond,e.[START])%1000)
                THEN 1 ELSE 0 END) AS FLAG_EXTREME_DURATION,
             LOG(1.0+CONVERT(float,e.TOTAL_CLAIM_COST)) AS COST_LOG
      INTO #f_encounters
      FROM #d_encounters e
      JOIN #d_patients p ON p.Id=e.PATIENT
      JOIN #d_payers y ON y.Id=e.PAYER
      LEFT JOIN #ProcedureCounts pc ON pc.ENCOUNTER=e.Id
      CROSS APPLY (VALUES((DATEDIFF_BIG(microsecond,e.[START],e.[STOP])+
           (DATEPART(nanosecond,e.[STOP])%1000-DATEPART(nanosecond,e.[START])%1000)/1000.0)/60000000.0)) a(Minutes);

      -- Keep each boundary test separate and count their union once per procedure.
      SELECT r.[START],r.[STOP],r.PATIENT,r.ENCOUNTER,r.CODE,r.[DESCRIPTION],r.BASE_COST,r.REASONCODE,r.REASONDESCRIPTION,
             ROW_NUMBER() OVER(ORDER BY CASE WHEN r.SourceRow IS NULL THEN 1 ELSE 0 END,r.SourceRow,
                 r.[START],r.[STOP],r.PATIENT,r.ENCOUNTER,r.CODE,r.[DESCRIPTION],r.BASE_COST,r.REASONCODE,r.REASONDESCRIPTION) AS ProcedureId,
             CONVERT(date,r.[START]) AS PROCEDURE_DATE,YEAR(r.[START]) AS [YEAR],a.Minutes AS DURATION_MIN,
             CONVERT(bit,CASE WHEN r.[STOP]<r.[START] THEN 1 ELSE 0 END) AS FLAG_INVALID_TIME,
             CONVERT(bit,CASE WHEN r.BASE_COST<0 THEN 1 ELSE 0 END) AS FLAG_NEGATIVE_COST,
             CONVERT(bit,CASE WHEN r.PATIENT<>e.PATIENT THEN 1 ELSE 0 END) AS FLAG_PATIENT_MISMATCH,
             CONVERT(bit,CASE WHEN r.[START]<e.[START] OR r.[STOP]>e.[STOP] THEN 1 ELSE 0 END) AS FLAG_OUTSIDE_ENCOUNTER,
             e.[START] AS ENCOUNTER_START,e.[STOP] AS ENCOUNTER_STOP,
             CONVERT(bit,CASE WHEN r.[START]<e.[START] THEN 1 ELSE 0 END) AS FLAG_BEFORE_ENCOUNTER,
             CONVERT(bit,CASE WHEN r.[STOP]>e.[STOP] THEN 1 ELSE 0 END) AS FLAG_AFTER_ENCOUNTER,
             CASE WHEN r.[START]<e.[START] THEN a.HoursBefore ELSE 0 END AS HOURS_BEFORE_ENCOUNTER,
             CASE WHEN r.[STOP]>e.[STOP] THEN a.HoursAfter ELSE 0 END AS HOURS_AFTER_ENCOUNTER,
             CONVERT(bit,0) AS FLAG_COST_OUTLIER
      INTO #f_procedures
      FROM #d_procedures r JOIN #d_encounters e ON e.Id=r.ENCOUNTER
      CROSS APPLY (VALUES (
          (DATEDIFF_BIG(microsecond,r.[START],r.[STOP])+(DATEPART(nanosecond,r.[STOP])%1000-DATEPART(nanosecond,r.[START])%1000)/1000.0)/60000000.0,
          (DATEDIFF_BIG(microsecond,r.[START],e.[START])+(DATEPART(nanosecond,e.[START])%1000-DATEPART(nanosecond,r.[START])%1000)/1000.0)/3600000000.0,
          (DATEDIFF_BIG(microsecond,e.[STOP],r.[STOP])+(DATEPART(nanosecond,r.[STOP])%1000-DATEPART(nanosecond,e.[STOP])%1000)/1000.0)/3600000000.0
      )) a(Minutes,HoursBefore,HoursAfter);

      -- Continuous upper log-IQR fences. Null categories form a group, as in pandas.
      WITH quartiles AS (
          SELECT Id,COST_LOG,COUNT_BIG(*) OVER(PARTITION BY ENCOUNTERCLASS) AS N,
                 PERCENTILE_CONT(0.25) WITHIN GROUP(ORDER BY COST_LOG) OVER(PARTITION BY ENCOUNTERCLASS) AS Q1,
                 PERCENTILE_CONT(0.75) WITHIN GROUP(ORDER BY COST_LOG) OVER(PARTITION BY ENCOUNTERCLASS) AS Q3
          FROM #f_encounters WHERE TOTAL_CLAIM_COST>=0
      )
      UPDATE e SET FLAG_COST_OUTLIER=1 FROM #f_encounters e JOIN quartiles q ON q.Id=e.Id
      WHERE q.N>=10 AND q.Q3>q.Q1 AND q.COST_LOG>q.Q3+1.5*(q.Q3-q.Q1);
      WITH amounts AS (
          SELECT ProcedureId,CODE,LOG(1.0+CONVERT(float,BASE_COST)) AS CostLog FROM #f_procedures WHERE BASE_COST>=0
      ), quartiles AS (
          SELECT ProcedureId,CostLog,COUNT_BIG(*) OVER(PARTITION BY CODE) AS N,
                 PERCENTILE_CONT(0.25) WITHIN GROUP(ORDER BY CostLog) OVER(PARTITION BY CODE) AS Q1,
                 PERCENTILE_CONT(0.75) WITHIN GROUP(ORDER BY CostLog) OVER(PARTITION BY CODE) AS Q3
          FROM amounts
      )
      UPDATE p SET FLAG_COST_OUTLIER=1 FROM #f_procedures p JOIN quartiles q ON q.ProcedureId=p.ProcedureId
      WHERE q.N>=10 AND q.Q3>q.Q1 AND q.CostLog>q.Q3+3.0*(q.Q3-q.Q1);

      -- Profile all source and engineered columns before publication.

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'Clean',N'patients',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM #f_patients r
      CROSS APPLY (VALUES (N'Id',CONVERT(nvarchar(max),r.[Id])), (N'BIRTHDATE',CONVERT(nvarchar(max),r.[BIRTHDATE])), (N'DEATHDATE',CONVERT(nvarchar(max),r.[DEATHDATE])), (N'PREFIX',CONVERT(nvarchar(max),r.[PREFIX])), (N'FIRST',CONVERT(nvarchar(max),r.[FIRST])), (N'LAST',CONVERT(nvarchar(max),r.[LAST])), (N'SUFFIX',CONVERT(nvarchar(max),r.[SUFFIX])), (N'MAIDEN',CONVERT(nvarchar(max),r.[MAIDEN])), (N'MARITAL',CONVERT(nvarchar(max),r.[MARITAL])), (N'RACE',CONVERT(nvarchar(max),r.[RACE])), (N'ETHNICITY',CONVERT(nvarchar(max),r.[ETHNICITY])), (N'GENDER',CONVERT(nvarchar(max),r.[GENDER])), (N'BIRTHPLACE',CONVERT(nvarchar(max),r.[BIRTHPLACE])), (N'ADDRESS',CONVERT(nvarchar(max),r.[ADDRESS])), (N'CITY',CONVERT(nvarchar(max),r.[CITY])), (N'STATE',CONVERT(nvarchar(max),r.[STATE])), (N'COUNTY',CONVERT(nvarchar(max),r.[COUNTY])), (N'ZIP',CONVERT(nvarchar(max),r.[ZIP])), (N'LAT',CONVERT(nvarchar(max),r.[LAT])), (N'LON',CONVERT(nvarchar(max),r.[LON])), (N'FULL_NAME',CONVERT(nvarchar(max),r.[FULL_NAME])), (N'IS_DECEASED',CONVERT(nvarchar(max),r.[IS_DECEASED])), (N'AGE',CONVERT(nvarchar(max),r.[AGE])), (N'FLAG_INVALID_AGE',CONVERT(nvarchar(max),r.[FLAG_INVALID_AGE])), (N'AGE_GROUP',CONVERT(nvarchar(max),r.[AGE_GROUP]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

UPDATE @summary
      SET RowsAfter=(SELECT COUNT_BIG(*) FROM #f_patients),
          MissingAfter=COALESCE((SELECT SUM(MissingCount) FROM @missing WHERE Phase='Clean' AND Dataset=N'patients'),0)
      WHERE Dataset=N'patients';

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'Clean',N'encounters',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM #f_encounters r
      CROSS APPLY (VALUES (N'Id',CONVERT(nvarchar(max),r.[Id])), (N'START',CONVERT(nvarchar(max),r.[START])), (N'STOP',CONVERT(nvarchar(max),r.[STOP])), (N'PATIENT',CONVERT(nvarchar(max),r.[PATIENT])), (N'ORGANIZATION',CONVERT(nvarchar(max),r.[ORGANIZATION])), (N'PAYER',CONVERT(nvarchar(max),r.[PAYER])), (N'ENCOUNTERCLASS',CONVERT(nvarchar(max),r.[ENCOUNTERCLASS])), (N'CODE',CONVERT(nvarchar(max),r.[CODE])), (N'DESCRIPTION',CONVERT(nvarchar(max),r.[DESCRIPTION])), (N'BASE_ENCOUNTER_COST',CONVERT(nvarchar(max),r.[BASE_ENCOUNTER_COST])), (N'TOTAL_CLAIM_COST',CONVERT(nvarchar(max),r.[TOTAL_CLAIM_COST])), (N'PAYER_COVERAGE',CONVERT(nvarchar(max),r.[PAYER_COVERAGE])), (N'REASONCODE',CONVERT(nvarchar(max),r.[REASONCODE])), (N'REASONDESCRIPTION',CONVERT(nvarchar(max),r.[REASONDESCRIPTION])), (N'ENCOUNTER_DATE',CONVERT(nvarchar(max),r.[ENCOUNTER_DATE])), (N'YEAR',CONVERT(nvarchar(max),r.[YEAR])), (N'MONTH',CONVERT(nvarchar(max),r.[MONTH])), (N'MONTH_NAME',CONVERT(nvarchar(max),r.[MONTH_NAME])), (N'DAY_OF_WEEK',CONVERT(nvarchar(max),r.[DAY_OF_WEEK])), (N'HOUR',CONVERT(nvarchar(max),r.[HOUR])), (N'DURATION_MIN',CONVERT(nvarchar(max),r.[DURATION_MIN])), (N'PAYER_NAME',CONVERT(nvarchar(max),r.[PAYER_NAME])), (N'IS_INSURED',CONVERT(nvarchar(max),r.[IS_INSURED])), (N'PATIENT_PAYS',CONVERT(nvarchar(max),r.[PATIENT_PAYS])), (N'COVERAGE_RATE',CONVERT(nvarchar(max),r.[COVERAGE_RATE])), (N'AGE_AT_ENCOUNTER',CONVERT(nvarchar(max),r.[AGE_AT_ENCOUNTER])), (N'PROCEDURE_COUNT',CONVERT(nvarchar(max),r.[PROCEDURE_COUNT])), (N'FLAG_BEFORE_BIRTH',CONVERT(nvarchar(max),r.[FLAG_BEFORE_BIRTH])), (N'FLAG_AFTER_DEATH',CONVERT(nvarchar(max),r.[FLAG_AFTER_DEATH])), (N'FLAG_INVALID_TIME',CONVERT(nvarchar(max),r.[FLAG_INVALID_TIME])), (N'FLAG_ZERO_COST',CONVERT(nvarchar(max),r.[FLAG_ZERO_COST])), (N'FLAG_NEGATIVE_COST',CONVERT(nvarchar(max),r.[FLAG_NEGATIVE_COST])), (N'FLAG_COVERAGE_GT_COST',CONVERT(nvarchar(max),r.[FLAG_COVERAGE_GT_COST])), (N'FLAG_COST_OUTLIER',CONVERT(nvarchar(max),r.[FLAG_COST_OUTLIER])), (N'FLAG_EXTREME_DURATION',CONVERT(nvarchar(max),r.[FLAG_EXTREME_DURATION])), (N'COST_LOG',CONVERT(nvarchar(max),r.[COST_LOG]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

UPDATE @summary
      SET RowsAfter=(SELECT COUNT_BIG(*) FROM #f_encounters),
          MissingAfter=COALESCE((SELECT SUM(MissingCount) FROM @missing WHERE Phase='Clean' AND Dataset=N'encounters'),0)
      WHERE Dataset=N'encounters';

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'Clean',N'procedures',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM #f_procedures r
      CROSS APPLY (VALUES (N'START',CONVERT(nvarchar(max),r.[START])), (N'STOP',CONVERT(nvarchar(max),r.[STOP])), (N'PATIENT',CONVERT(nvarchar(max),r.[PATIENT])), (N'ENCOUNTER',CONVERT(nvarchar(max),r.[ENCOUNTER])), (N'CODE',CONVERT(nvarchar(max),r.[CODE])), (N'DESCRIPTION',CONVERT(nvarchar(max),r.[DESCRIPTION])), (N'BASE_COST',CONVERT(nvarchar(max),r.[BASE_COST])), (N'REASONCODE',CONVERT(nvarchar(max),r.[REASONCODE])), (N'REASONDESCRIPTION',CONVERT(nvarchar(max),r.[REASONDESCRIPTION])), (N'PROCEDURE_DATE',CONVERT(nvarchar(max),r.[PROCEDURE_DATE])), (N'YEAR',CONVERT(nvarchar(max),r.[YEAR])), (N'DURATION_MIN',CONVERT(nvarchar(max),r.[DURATION_MIN])), (N'FLAG_INVALID_TIME',CONVERT(nvarchar(max),r.[FLAG_INVALID_TIME])), (N'FLAG_NEGATIVE_COST',CONVERT(nvarchar(max),r.[FLAG_NEGATIVE_COST])), (N'FLAG_PATIENT_MISMATCH',CONVERT(nvarchar(max),r.[FLAG_PATIENT_MISMATCH])), (N'FLAG_OUTSIDE_ENCOUNTER',CONVERT(nvarchar(max),r.[FLAG_OUTSIDE_ENCOUNTER])), (N'ENCOUNTER_START',CONVERT(nvarchar(max),r.[ENCOUNTER_START])), (N'ENCOUNTER_STOP',CONVERT(nvarchar(max),r.[ENCOUNTER_STOP])), (N'FLAG_BEFORE_ENCOUNTER',CONVERT(nvarchar(max),r.[FLAG_BEFORE_ENCOUNTER])), (N'FLAG_AFTER_ENCOUNTER',CONVERT(nvarchar(max),r.[FLAG_AFTER_ENCOUNTER])), (N'HOURS_BEFORE_ENCOUNTER',CONVERT(nvarchar(max),r.[HOURS_BEFORE_ENCOUNTER])), (N'HOURS_AFTER_ENCOUNTER',CONVERT(nvarchar(max),r.[HOURS_AFTER_ENCOUNTER])), (N'FLAG_COST_OUTLIER',CONVERT(nvarchar(max),r.[FLAG_COST_OUTLIER]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

UPDATE @summary
      SET RowsAfter=(SELECT COUNT_BIG(*) FROM #f_procedures),
          MissingAfter=COALESCE((SELECT SUM(MissingCount) FROM @missing WHERE Phase='Clean' AND Dataset=N'procedures'),0)
      WHERE Dataset=N'procedures';

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'Clean',N'payers',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM #d_payers r
      CROSS APPLY (VALUES (N'Id',CONVERT(nvarchar(max),r.[Id])), (N'NAME',CONVERT(nvarchar(max),r.[NAME])), (N'ADDRESS',CONVERT(nvarchar(max),r.[ADDRESS])), (N'CITY',CONVERT(nvarchar(max),r.[CITY])), (N'STATE_HEADQUARTERED',CONVERT(nvarchar(max),r.[STATE_HEADQUARTERED])), (N'ZIP',CONVERT(nvarchar(max),r.[ZIP])), (N'PHONE',CONVERT(nvarchar(max),r.[PHONE]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

UPDATE @summary
      SET RowsAfter=(SELECT COUNT_BIG(*) FROM #d_payers),
          MissingAfter=COALESCE((SELECT SUM(MissingCount) FROM @missing WHERE Phase='Clean' AND Dataset=N'payers'),0)
      WHERE Dataset=N'payers';

INSERT @missing (Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT 'Clean',N'organizations',v.ColumnName,COUNT_BIG(*),COUNT_BIG(*)-COUNT_BIG(v.PresentValue)
      FROM #d_organizations r
      CROSS APPLY (VALUES (N'Id',CONVERT(nvarchar(max),r.[Id])), (N'NAME',CONVERT(nvarchar(max),r.[NAME])), (N'ADDRESS',CONVERT(nvarchar(max),r.[ADDRESS])), (N'CITY',CONVERT(nvarchar(max),r.[CITY])), (N'STATE',CONVERT(nvarchar(max),r.[STATE])), (N'ZIP',CONVERT(nvarchar(max),r.[ZIP])), (N'LAT',CONVERT(nvarchar(max),r.[LAT])), (N'LON',CONVERT(nvarchar(max),r.[LON]))) v(ColumnName,PresentValue)
      GROUP BY v.ColumnName;

UPDATE @summary
      SET RowsAfter=(SELECT COUNT_BIG(*) FROM #d_organizations),
          MissingAfter=COALESCE((SELECT SUM(MissingCount) FROM @missing WHERE Phase='Clean' AND Dataset=N'organizations'),0)
      WHERE Dataset=N'organizations';

-- Recheck mandatory key, duplication, relationship, age and conversion conditions.
      SET @phase='Final';
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Final',Dataset,
             CASE CheckName WHEN N'Rows With Duplicate Keys' THEN N'unique_ids' ELSE N'valid_ids' END,
             IssueCount,'Critical'
      FROM @checks WHERE Phase='Duplicate' AND CheckName IN(N'Rows With Duplicate Keys',N'Missing Primary Keys');
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Final',Dataset,CheckName,IssueCount,'Critical' FROM @checks WHERE Phase='Integrity';
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Final',N'project',N'critical_data_validation',COALESCE(SUM(IssueCount),0),'Critical'
      FROM @checks WHERE Phase='Validation'
      UNION ALL SELECT 'Final',N'project',N'valid_conversions',COALESCE(SUM(IssueCount),0),'Critical'
      FROM @checks WHERE Phase='Conversion'
      UNION ALL SELECT 'Final',N'patients',N'valid_ages',COUNT_BIG(*),'Critical'
      FROM #f_patients WHERE FLAG_INVALID_AGE=1;
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Final',s.Dataset,N'no_duplicates',ABS(s.RowsBefore-s.RowsAfter-c.IssueCount),'Critical'
      FROM @summary s JOIN @checks c ON c.Dataset=s.Dataset AND c.Phase='Duplicate' AND c.CheckName=N'Exact Duplicates';
      INSERT @flagged (Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT 'Final',N'patients',N'valid_ages',Id,CONCAT(N'Age: ',AGE) FROM #f_patients WHERE FLAG_INVALID_AGE=1;

      -- Keep warnings and informational flags. Invalid age also participates in the mandatory gate.
      INSERT @checks (Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT 'Quality',N'project',N'Mandatory Validation Failures',COUNT_BIG(*),'Critical'
      FROM @checks WHERE Phase='Final' AND IssueCount>0
      UNION ALL SELECT 'Quality',N'encounters',N'Encounters After Death',COUNT_BIG(*),'Warning' FROM #f_encounters WHERE FLAG_AFTER_DEATH=1
      UNION ALL SELECT 'Quality',N'encounters',N'Encounters Before Birth',COUNT_BIG(*),'Warning' FROM #f_encounters WHERE FLAG_BEFORE_BIRTH=1
      UNION ALL SELECT 'Quality',N'procedures',N'Procedures Outside Encounter',COUNT_BIG(*),'Warning' FROM #f_procedures WHERE FLAG_OUTSIDE_ENCOUNTER=1
      UNION ALL SELECT 'Quality',N'patients',N'Invalid Patient Ages',COUNT_BIG(*),'Warning' FROM #f_patients WHERE FLAG_INVALID_AGE=1
      UNION ALL SELECT 'Quality',N'encounters',N'Extreme Encounter Durations',COUNT_BIG(*),'Warning' FROM #f_encounters WHERE FLAG_EXTREME_DURATION=1
      UNION ALL SELECT 'Quality',N'encounters',N'Zero-Cost Encounters',COUNT_BIG(*),'Information' FROM #f_encounters WHERE FLAG_ZERO_COST=1
      UNION ALL SELECT 'Quality',N'encounters',N'Encounter Cost Outliers',COUNT_BIG(*),'Information' FROM #f_encounters WHERE FLAG_COST_OUTLIER=1
      UNION ALL SELECT 'Quality',N'procedures',N'Procedure Cost Outliers',COUNT_BIG(*),'Information' FROM #f_procedures WHERE FLAG_COST_OUTLIER=1;
      IF EXISTS (SELECT 1 FROM @checks WHERE Phase='Final' AND IssueCount>0)
          THROW 50019,'Mandatory validation failed. Inspect the Final report.',1;
      SET @status=CASE WHEN EXISTS(SELECT 1 FROM @checks WHERE Phase='Quality' AND Severity='Warning' AND IssueCount>0)
                       THEN 'PASSED WITH WARNINGS' ELSE 'PASSED' END;

      -- Publish a complete replacement in foreign-key order only after the gates pass.
      SET @phase='Publish';
      DELETE FROM clean.procedures;
      DELETE FROM clean.encounters;
      DELETE FROM clean.patients;
      DELETE FROM clean.payers;
      DELETE FROM clean.organizations;
      DELETE FROM clean.Calendar;

INSERT clean.patients ([Id], [BIRTHDATE], [DEATHDATE], [PREFIX], [FIRST], [LAST], [SUFFIX], [MAIDEN], [MARITAL], [RACE], [ETHNICITY], [GENDER], [BIRTHPLACE], [ADDRESS], [CITY], [STATE], [COUNTY], [ZIP], [LAT], [LON], [FULL_NAME], [IS_DECEASED], [AGE], [FLAG_INVALID_AGE], [AGE_GROUP])
      SELECT [Id], [BIRTHDATE], [DEATHDATE], [PREFIX], [FIRST], [LAST], [SUFFIX], [MAIDEN], [MARITAL], [RACE], [ETHNICITY], [GENDER], [BIRTHPLACE], [ADDRESS], [CITY], [STATE], [COUNTY], [ZIP], [LAT], [LON], [FULL_NAME], [IS_DECEASED], [AGE], [FLAG_INVALID_AGE], [AGE_GROUP] FROM #f_patients;

INSERT clean.payers ([Id], [NAME], [ADDRESS], [CITY], [STATE_HEADQUARTERED], [ZIP], [PHONE])
      SELECT [Id], [NAME], [ADDRESS], [CITY], [STATE_HEADQUARTERED], [ZIP], [PHONE] FROM #d_payers;

INSERT clean.organizations ([Id], [NAME], [ADDRESS], [CITY], [STATE], [ZIP], [LAT], [LON])
      SELECT [Id], [NAME], [ADDRESS], [CITY], [STATE], [ZIP], [LAT], [LON] FROM #d_organizations;

INSERT clean.encounters ([Id], [START], [STOP], [PATIENT], [ORGANIZATION], [PAYER], [ENCOUNTERCLASS], [CODE], [DESCRIPTION], [BASE_ENCOUNTER_COST], [TOTAL_CLAIM_COST], [PAYER_COVERAGE], [REASONCODE], [REASONDESCRIPTION], [ENCOUNTER_DATE], [YEAR], [MONTH], [MONTH_NAME], [DAY_OF_WEEK], [HOUR], [DURATION_MIN], [PAYER_NAME], [IS_INSURED], [PATIENT_PAYS], [COVERAGE_RATE], [AGE_AT_ENCOUNTER], [PROCEDURE_COUNT], [FLAG_BEFORE_BIRTH], [FLAG_AFTER_DEATH], [FLAG_INVALID_TIME], [FLAG_ZERO_COST], [FLAG_NEGATIVE_COST], [FLAG_COVERAGE_GT_COST], [FLAG_COST_OUTLIER], [FLAG_EXTREME_DURATION], [COST_LOG], [SourceRow])
      SELECT [Id], [START], [STOP], [PATIENT], [ORGANIZATION], [PAYER], [ENCOUNTERCLASS], [CODE], [DESCRIPTION], [BASE_ENCOUNTER_COST], [TOTAL_CLAIM_COST], [PAYER_COVERAGE], [REASONCODE], [REASONDESCRIPTION], [ENCOUNTER_DATE], [YEAR], [MONTH], [MONTH_NAME], [DAY_OF_WEEK], [HOUR], [DURATION_MIN], [PAYER_NAME], [IS_INSURED], [PATIENT_PAYS], [COVERAGE_RATE], [AGE_AT_ENCOUNTER], [PROCEDURE_COUNT], [FLAG_BEFORE_BIRTH], [FLAG_AFTER_DEATH], [FLAG_INVALID_TIME], [FLAG_ZERO_COST], [FLAG_NEGATIVE_COST], [FLAG_COVERAGE_GT_COST], [FLAG_COST_OUTLIER], [FLAG_EXTREME_DURATION], [COST_LOG], [SourceRow] FROM #f_encounters;

INSERT clean.procedures ([START], [STOP], [PATIENT], [ENCOUNTER], [CODE], [DESCRIPTION], [BASE_COST], [REASONCODE], [REASONDESCRIPTION], [ProcedureId], [PROCEDURE_DATE], [YEAR], [DURATION_MIN], [FLAG_INVALID_TIME], [FLAG_NEGATIVE_COST], [FLAG_PATIENT_MISMATCH], [FLAG_OUTSIDE_ENCOUNTER], [ENCOUNTER_START], [ENCOUNTER_STOP], [FLAG_BEFORE_ENCOUNTER], [FLAG_AFTER_ENCOUNTER], [HOURS_BEFORE_ENCOUNTER], [HOURS_AFTER_ENCOUNTER], [FLAG_COST_OUTLIER])
      SELECT [START], [STOP], [PATIENT], [ENCOUNTER], [CODE], [DESCRIPTION], [BASE_COST], [REASONCODE], [REASONDESCRIPTION], [ProcedureId], [PROCEDURE_DATE], [YEAR], [DURATION_MIN], [FLAG_INVALID_TIME], [FLAG_NEGATIVE_COST], [FLAG_PATIENT_MISMATCH], [FLAG_OUTSIDE_ENCOUNTER], [ENCOUNTER_START], [ENCOUNTER_STOP], [FLAG_BEFORE_ENCOUNTER], [FLAG_AFTER_ENCOUNTER], [HOURS_BEFORE_ENCOUNTER], [HOURS_AFTER_ENCOUNTER], [FLAG_COST_OUTLIER] FROM #f_procedures;

-- Calendar includes every date from the first start through the last stop.
      WITH dates AS (
          SELECT @minDate AS CalendarDate
          UNION ALL
          SELECT DATEADD(day,1,CalendarDate) FROM dates WHERE CalendarDate<@maxDate
      )
      INSERT clean.Calendar ([Date],[Day],DayName,[Month],Quarter,[Year])
      SELECT CalendarDate,DAY(CalendarDate),DATENAME(weekday,CalendarDate),DATENAME(month,CalendarDate),
             CONCAT('Q',DATEPART(quarter,CalendarDate)),YEAR(CalendarDate)
      FROM dates OPTION(MAXRECURSION 0);

      -- Record diagnostics as part of the same successful publication.
      INSERT audit.CheckResult (RunId,Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT @runId,Phase,Dataset,CheckName,IssueCount,Severity FROM @checks;
      INSERT audit.MissingValue (RunId,Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT @runId,Phase,Dataset,ColumnName,[RowCount],MissingCount FROM @missing;
      INSERT audit.FlaggedInput (RunId,Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT @runId,Phase,Dataset,CheckName,RecordKey,Detail FROM @flagged;
      INSERT audit.DataSummary (RunId,Dataset,Rows_Before,Columns_Before,Missing_Before,Raw_Exact_Duplicates,Rows_After,Missing_After)
      SELECT @runId,Dataset,RowsBefore,ColumnCount,MissingBefore,RawDuplicates,RowsAfter,MissingAfter FROM @summary;
      UPDATE audit.RefreshRun SET ImportId=@importId,CompletedUtc=SYSUTCDATETIME(),[Status]=@status,
              [Message]=N'Clean tables and calendar published.' WHERE RunId=@runId;
      UPDATE audit.PublicationState SET RunId=@runId WHERE Singleton=1;
      IF @@ROWCOUNT=0 INSERT audit.PublicationState (Singleton,RunId) VALUES (1,@runId);
      COMMIT TRANSACTION;
      SET @PublishedRunId=@runId;
      SELECT RunId,ImportId,[Status],[Message] FROM audit.RefreshRun WHERE RunId=@runId;
    END TRY
    BEGIN CATCH
      IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
      SET @message=CONCAT(N'Phase ',@phase,N'. SQL error ',ERROR_NUMBER(),N': ',ERROR_MESSAGE());
      BEGIN TRANSACTION;
      INSERT audit.CheckResult (RunId,Phase,Dataset,CheckName,IssueCount,Severity)
      SELECT @runId,Phase,Dataset,CheckName,IssueCount,Severity FROM @checks;
      INSERT audit.MissingValue (RunId,Phase,Dataset,ColumnName,[RowCount],MissingCount)
      SELECT @runId,Phase,Dataset,ColumnName,[RowCount],MissingCount FROM @missing;
      INSERT audit.FlaggedInput (RunId,Phase,Dataset,CheckName,RecordKey,Detail)
      SELECT @runId,Phase,Dataset,CheckName,RecordKey,Detail FROM @flagged;
      INSERT audit.DataSummary (RunId,Dataset,Rows_Before,Columns_Before,Missing_Before,Raw_Exact_Duplicates,Rows_After,Missing_After)
      SELECT @runId,Dataset,RowsBefore,ColumnCount,MissingBefore,RawDuplicates,RowsAfter,MissingAfter FROM @summary;
      UPDATE audit.RefreshRun SET ImportId=@importId,CompletedUtc=SYSUTCDATETIME(),[Status]='FAILED',[Message]=@message
      WHERE RunId=@runId;
      COMMIT TRANSACTION;
      SELECT RunId,ImportId,[Status],[Message] FROM audit.RefreshRun WHERE RunId=@runId;
      THROW;
    END CATCH;
END;
GO
EXEC clean.Refresh;

IF OBJECT_ID(N'analytics.RefreshModel', N'P') IS NOT NULL
    EXEC analytics.RefreshModel;
GO
