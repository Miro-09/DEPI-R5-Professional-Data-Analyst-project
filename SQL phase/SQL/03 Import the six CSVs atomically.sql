-- Cell 04: Import the six CSVs atomically
-- Run in HospitalPatientRecords. Edit only @CsvFolder in the last batch. Results show six imported counts.
-- The folder is read from the SQL Server host. A remote instance needs a server-local path or a readable UNC share.
-- Error 4861 with OS error 2/3 means check names and path. OS error 5 means check read access for the bulk access identity.
-- A separate SSMS query tab is fine. Execute the entire cell, including any GO lines.

USE HospitalPatientRecords;
GO

-- Define a loader that stages all files before replacing any current raw data.
CREATE OR ALTER PROCEDURE raw.ImportCsv @CsvFolder nvarchar(3000), @ImportedId bigint=NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @@TRANCOUNT<>0 THROW 50002, 'Run the loader outside an open transaction.', 1;
    IF NULLIF(TRIM(@CsvFolder),N'') IS NULL THROW 50003, 'Set the CSV folder in Cell 04.', 1;
    IF RIGHT(@CsvFolder,1)<>N'\' SET @CsvFolder+=N'\';

    DECLARE @importId bigint, @lockResult int, @index int=1, @dataset sysname, @filename nvarchar(128),
            @expectedHeader nvarchar(1000), @actualHeader nvarchar(1000), @path nvarchar(4000),
            @bulk nvarchar(max), @sql nvarchar(max), @message nvarchar(4000),
            @bytes varbinary(max), @fileText nvarchar(max), @final nvarchar(max),
            @expectedRows bigint,@rows bigint,@headerEnd int,@hasTerminator bit,
            @rowTerm varchar(10),@prefix nvarchar(max),@width int,@pivot nvarchar(max),
            @columnList nvarchar(max), @bulkError nvarchar(4000);
    DECLARE @files table (FileIndex int PRIMARY KEY, Dataset sysname, Filename nvarchar(128), Header nvarchar(1000));
    INSERT @files (FileIndex,Dataset,Filename,Header) VALUES

(1,N'patients',N'patients(1).csv',N'Id,BIRTHDATE,DEATHDATE,PREFIX,FIRST,LAST,SUFFIX,MAIDEN,MARITAL,RACE,ETHNICITY,GENDER,BIRTHPLACE,ADDRESS,CITY,STATE,COUNTY,ZIP,LAT,LON'),

(2,N'encounters',N'encounters(1).csv',N'Id,START,STOP,PATIENT,ORGANIZATION,PAYER,ENCOUNTERCLASS,CODE,DESCRIPTION,BASE_ENCOUNTER_COST,TOTAL_CLAIM_COST,PAYER_COVERAGE,REASONCODE,REASONDESCRIPTION'),

(3,N'procedures',N'procedures(1).csv',N'START,STOP,PATIENT,ENCOUNTER,CODE,DESCRIPTION,BASE_COST,REASONCODE,REASONDESCRIPTION'),

(4,N'payers',N'payers(1).csv',N'Id,NAME,ADDRESS,CITY,STATE_HEADQUARTERED,ZIP,PHONE'),

(5,N'organizations',N'organizations(1).csv',N'Id,NAME,ADDRESS,CITY,STATE,ZIP,LAT,LON'),

(6,N'data_dictionary',N'data_dictionary(1).csv',N'Table,Field,Description');

SELECT TOP (0) [Id], [BIRTHDATE], [DEATHDATE], [PREFIX], [FIRST], [LAST], [SUFFIX], [MAIDEN], [MARITAL], [RACE], [ETHNICITY], [GENDER], [BIRTHPLACE], [ADDRESS], [CITY], [STATE], [COUNTY], [ZIP], [LAT], [LON] INTO #in_patients FROM raw.patients;

SELECT TOP (0) [Id], [START], [STOP], [PATIENT], [ORGANIZATION], [PAYER], [ENCOUNTERCLASS], [CODE], [DESCRIPTION], [BASE_ENCOUNTER_COST], [TOTAL_CLAIM_COST], [PAYER_COVERAGE], [REASONCODE], [REASONDESCRIPTION] INTO #in_encounters FROM raw.encounters;

SELECT TOP (0) [START], [STOP], [PATIENT], [ENCOUNTER], [CODE], [DESCRIPTION], [BASE_COST], [REASONCODE], [REASONDESCRIPTION] INTO #in_procedures FROM raw.procedures;

SELECT TOP (0) [Id], [NAME], [ADDRESS], [CITY], [STATE_HEADQUARTERED], [ZIP], [PHONE] INTO #in_payers FROM raw.payers;

SELECT TOP (0) [Id], [NAME], [ADDRESS], [CITY], [STATE], [ZIP], [LAT], [LON] INTO #in_organizations FROM raw.organizations;

SELECT TOP (0) [Table], [Field], [Description] INTO #in_data_dictionary FROM raw.data_dictionary;

CREATE TABLE #SourceOrder (Dataset sysname NOT NULL, SourceRow bigint NOT NULL, LookupKey nvarchar(400) NOT NULL);
    CREATE TABLE #ImportCount (Dataset sysname PRIMARY KEY, ImportedRows bigint NOT NULL, FinalRecordFallback bit NOT NULL);
    CREATE TABLE #Lines (SourceRow bigint PRIMARY KEY, Line nvarchar(max) NOT NULL);

    INSERT audit.ImportRun (CsvFolder) VALUES (@CsvFolder);
    SET @importId=SCOPE_IDENTITY();
    BEGIN TRY
      WHILE @index<=6
      BEGIN
        SELECT @dataset=Dataset,@filename=Filename,@expectedHeader=Header FROM @files WHERE FileIndex=@index;
        SET @path=@CsvFolder+@filename;

        -- Inspect bytes for a BOM, source header, physical row count and line ending.
        SET @sql=N'SELECT @data=BulkColumn FROM OPENROWSET(BULK N'''
               +REPLACE(@path,N'''',N'''''')+N''', SINGLE_BLOB) AS src;';
        SET @bytes=NULL;
        EXEC sys.sp_executesql @sql,N'@data varbinary(max) OUTPUT',@data=@bytes OUTPUT;
        IF SUBSTRING(@bytes,1,3)=0xEFBBBF SET @bytes=SUBSTRING(@bytes,4,2147483647);
        SET @fileText=CONVERT(nvarchar(max),CONVERT(varchar(max),@bytes) COLLATE Latin1_General_100_BIN2_UTF8);
        SET @headerEnd=CHARINDEX(NCHAR(10),@fileText);
        IF @headerEnd=0 THROW 50004, 'CSV must contain a header followed by a line break.', 1;
        SET @rowTerm=CASE WHEN SUBSTRING(@fileText,@headerEnd-1,1)=NCHAR(13) THEN '0x0d0a' ELSE '0x0a' END;
        SET @actualHeader=REPLACE(LEFT(@fileText,@headerEnd-1),NCHAR(13),N'');
        IF @actualHeader COLLATE Latin1_General_100_BIN2<>@expectedHeader
        BEGIN
            SET @message=CONCAT(N'Unexpected header in ',@filename,N'. Expected ',@expectedHeader);
            THROW 50005,@message,1;
        END;
        SET @hasTerminator=CASE WHEN RIGHT(@fileText,1)=NCHAR(10) THEN 1 ELSE 0 END;
        IF CHARINDEX(NCHAR(57344),@fileText)>0 THROW 50006, 'Unexpected private-use character in source file.', 1;

        -- Read physical ordinals independently of insertion order in SQL Server.
        TRUNCATE TABLE #Lines;
        INSERT #Lines (SourceRow,Line)
        SELECT CONVERT(bigint,j.[key]),j.value
        FROM OPENJSON(N'["'+REPLACE(STRING_ESCAPE(REPLACE(@fileText,NCHAR(10),NCHAR(57344)),'json'),
            NCHAR(57344),N'","')+N'"]') AS j
        WHERE CONVERT(bigint,j.[key])>0 AND DATALENGTH(j.value)>0;
        SELECT @expectedRows=COUNT_BIG(*) FROM #Lines;
        IF @expectedRows=0 THROW 50007, 'A CSV has no data records.', 1;
        IF @dataset IN (N'patients',N'encounters',N'payers',N'organizations')
            INSERT #SourceOrder (Dataset,SourceRow,LookupKey)
            SELECT @dataset,SourceRow,LEFT(Line,CHARINDEX(N',',Line+N',')-1) FROM #Lines;
        IF @dataset=N'procedures'
            INSERT #SourceOrder (Dataset,SourceRow,LookupKey)
            SELECT @dataset,l.SourceRow,LEFT(l.Line,p5.n-1)
            FROM #Lines l
            CROSS APPLY (VALUES(CHARINDEX(N',',l.Line))) p1(n)
            CROSS APPLY (VALUES(CHARINDEX(N',',l.Line,p1.n+1))) p2(n)
            CROSS APPLY (VALUES(CHARINDEX(N',',l.Line,p2.n+1))) p3(n)
            CROSS APPLY (VALUES(CHARINDEX(N',',l.Line,p3.n+1))) p4(n)
            CROSS APPLY (VALUES(CHARINDEX(N',',l.Line,p4.n+1))) p5(n)
            WHERE p5.n>0;

        -- Use SQL Server's CSV reader, preserving empty fields and decoded UTF-8 text.
        SET @prefix=N'BULK INSERT '+QUOTENAME(N'#in_'+@dataset)+N' FROM N'''
                 +REPLACE(@path,N'''',N'''''')+N''' WITH (FORMAT=''CSV'', FIRSTROW=2, '
                 +N'FIELDQUOTE=''"'', FIELDTERMINATOR='','', CODEPAGE=''65001'', DATAFILETYPE=''char'', '
                 +N'ROWTERMINATOR='''+@rowTerm+N''', KEEPNULLS, MAXERRORS=0';
        SET @bulk=@prefix+N');';
        SET @bulkError=NULL;
        SET @rows=0;
        BEGIN TRY
            EXEC sys.sp_executesql @bulk;
        END TRY
        BEGIN CATCH
            IF @hasTerminator=1 THROW;
            SET @bulkError=ERROR_MESSAGE();
        END CATCH;
        SET @sql=N'SELECT @n=COUNT_BIG(*) FROM '+QUOTENAME(N'#in_'+@dataset)+N';';
        EXEC sys.sp_executesql @sql,N'@n bigint OUTPUT',@n=@rows OUTPUT;

        -- If EOF handling dropped the last row, reread the terminated prefix and parse that final row.
        IF @hasTerminator=0 AND (@rows=@expectedRows-1 OR @bulkError IS NOT NULL)
        BEGIN
            SET @sql=N'TRUNCATE TABLE '+QUOTENAME(N'#in_'+@dataset)+N';';
            EXEC sys.sp_executesql @sql;
            IF @expectedRows>1
            BEGIN
                SET @bulk=@prefix+N', LASTROW='+CONVERT(nvarchar(30),@expectedRows)+N');';
                EXEC sys.sp_executesql @bulk;
            END;
            SELECT TOP(1) @final=Line FROM #Lines ORDER BY SourceRow DESC;
            SELECT @width=COUNT(*),
                   @columnList=STRING_AGG(CONVERT(nvarchar(max),QUOTENAME(name)),N',') WITHIN GROUP (ORDER BY column_id),
                   @pivot=STRING_AGG(CONVERT(nvarchar(max),N'MAX(CASE WHEN Ordinal='
                        +CONVERT(nvarchar(10),column_id)+N' THEN FieldValue END)'),N',') WITHIN GROUP (ORDER BY column_id)
            FROM sys.columns WHERE object_id=OBJECT_ID(N'raw.'+@dataset);
            IF (SELECT COUNT(*) FROM raw.CsvRecord(@final))<>@width
                THROW 50008,'Unterminated final CSV record has an invalid field count.',1;
            SET @sql=N'INSERT '+QUOTENAME(N'#in_'+@dataset)+N' ('+@columnList+N') SELECT '+@pivot
                   +N' FROM raw.CsvRecord(@record);';
            EXEC sys.sp_executesql @sql,N'@record nvarchar(max)',@record=@final;
            INSERT #ImportCount VALUES (@dataset,@expectedRows,1);
        END
        ELSE INSERT #ImportCount VALUES (@dataset,@expectedRows,0);
        SET @sql=N'SELECT @n=COUNT_BIG(*) FROM '+QUOTENAME(N'#in_'+@dataset)+N';';
        EXEC sys.sp_executesql @sql,N'@n bigint OUTPUT',@n=@rows OUTPUT;
        IF @rows<>@expectedRows THROW 50009, 'Bulk row count differs from the physical CSV data-row count.', 1;
        SET @index+=1;
      END;

      -- Publish all six sources and their source ordinals as one transaction.
      BEGIN TRANSACTION;
      EXEC @lockResult=sys.sp_getapplock @Resource=N'HospitalPatientRecords.Publish',
          @LockMode=N'Exclusive',@LockOwner=N'Transaction',@LockTimeout=60000;
      IF @lockResult<0 THROW 50010, 'Could not acquire the project publish lock.', 1;

DELETE FROM raw.patients;
        INSERT raw.patients ([Id], [BIRTHDATE], [DEATHDATE], [PREFIX], [FIRST], [LAST], [SUFFIX], [MAIDEN], [MARITAL], [RACE], [ETHNICITY], [GENDER], [BIRTHPLACE], [ADDRESS], [CITY], [STATE], [COUNTY], [ZIP], [LAT], [LON]) SELECT [Id], [BIRTHDATE], [DEATHDATE], [PREFIX], [FIRST], [LAST], [SUFFIX], [MAIDEN], [MARITAL], [RACE], [ETHNICITY], [GENDER], [BIRTHPLACE], [ADDRESS], [CITY], [STATE], [COUNTY], [ZIP], [LAT], [LON] FROM #in_patients;

DELETE FROM raw.encounters;
        INSERT raw.encounters ([Id], [START], [STOP], [PATIENT], [ORGANIZATION], [PAYER], [ENCOUNTERCLASS], [CODE], [DESCRIPTION], [BASE_ENCOUNTER_COST], [TOTAL_CLAIM_COST], [PAYER_COVERAGE], [REASONCODE], [REASONDESCRIPTION]) SELECT [Id], [START], [STOP], [PATIENT], [ORGANIZATION], [PAYER], [ENCOUNTERCLASS], [CODE], [DESCRIPTION], [BASE_ENCOUNTER_COST], [TOTAL_CLAIM_COST], [PAYER_COVERAGE], [REASONCODE], [REASONDESCRIPTION] FROM #in_encounters;

DELETE FROM raw.procedures;
        INSERT raw.procedures ([START], [STOP], [PATIENT], [ENCOUNTER], [CODE], [DESCRIPTION], [BASE_COST], [REASONCODE], [REASONDESCRIPTION]) SELECT [START], [STOP], [PATIENT], [ENCOUNTER], [CODE], [DESCRIPTION], [BASE_COST], [REASONCODE], [REASONDESCRIPTION] FROM #in_procedures;

DELETE FROM raw.payers;
        INSERT raw.payers ([Id], [NAME], [ADDRESS], [CITY], [STATE_HEADQUARTERED], [ZIP], [PHONE]) SELECT [Id], [NAME], [ADDRESS], [CITY], [STATE_HEADQUARTERED], [ZIP], [PHONE] FROM #in_payers;

DELETE FROM raw.organizations;
        INSERT raw.organizations ([Id], [NAME], [ADDRESS], [CITY], [STATE], [ZIP], [LAT], [LON]) SELECT [Id], [NAME], [ADDRESS], [CITY], [STATE], [ZIP], [LAT], [LON] FROM #in_organizations;

DELETE FROM raw.data_dictionary;
        INSERT raw.data_dictionary ([Table], [Field], [Description]) SELECT [Table], [Field], [Description] FROM #in_data_dictionary;

DELETE FROM raw.SourceOrder;
        INSERT raw.SourceOrder (Dataset,SourceRow,LookupKey) SELECT Dataset,SourceRow,LookupKey FROM #SourceOrder;
        UPDATE audit.ImportRun SET CompletedUtc=SYSUTCDATETIME(),Succeeded=1,[Message]=N'All six CSVs staged.'
        WHERE ImportId=@importId;
        UPDATE raw.ImportState SET ImportId=@importId WHERE Singleton=1;
        IF @@ROWCOUNT=0 INSERT raw.ImportState (Singleton,ImportId) VALUES (1,@importId);
      COMMIT TRANSACTION;
      SET @ImportedId=@importId;
      SELECT @importId AS ImportId,Dataset,ImportedRows,FinalRecordFallback FROM #ImportCount ORDER BY Dataset;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        SET @message=CONCAT(N'Import failed for ',COALESCE(@path,N'(no path)'),
                           N'. SQL error ',ERROR_NUMBER(),N': ',ERROR_MESSAGE());
        UPDATE audit.ImportRun SET CompletedUtc=SYSUTCDATETIME(),Succeeded=0,[Message]=@message WHERE ImportId=@importId;
        SELECT ImportId,Succeeded,[Message] FROM audit.ImportRun WHERE ImportId=@importId;
        THROW;
    END CATCH;
END;
GO
-- Edit this one setting before running Cell 04. Copy or rename the attached files to the (1) names.
DECLARE @CsvFolder nvarchar(3000) = N'C:\Users\mosta\Desktop\Hospital+Patient+Records';
EXEC raw.ImportCsv @CsvFolder = @CsvFolder;
