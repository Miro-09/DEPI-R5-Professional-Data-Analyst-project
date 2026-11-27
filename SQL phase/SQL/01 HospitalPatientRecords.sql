 -- Cell 01: Check the connected database engine
-- Run in the currently connected database. Results show instance, engine version, edition, and database.
-- SSMS 21 is the client. Check its version in Help > About. This script targets Windows SQL Server 2019+.
-- A separate SSMS query tab is fine. Execute the entire cell, including any GO lines.

SELECT @@SERVERNAME AS InstanceName,
       SERVERPROPERTY('ProductVersion') AS EngineVersion,
       SERVERPROPERTY('ProductMajorVersion') AS EngineMajorVersion,
       SERVERPROPERTY('Edition') AS Edition,
       SERVERPROPERTY('EngineEdition') AS EngineEdition,
       DB_NAME() AS CurrentDatabase, @@VERSION AS EngineBuild,
       CASE WHEN TRY_CONVERT(int,SERVERPROPERTY('ProductMajorVersion')) >= 15
            THEN 'PASS' ELSE 'FAIL' END AS EngineVersionCheck;
GO

-- Cell 02: Create the project database, raw tables and audit tables
-- Starts in master, then switches to HospitalPatientRecords. Messages confirm setup. No edits.
-- A separate SSMS query tab is fine. Execute the entire cell, including any GO lines.

USE master;
GO
IF TRY_CONVERT(int,SERVERPROPERTY('ProductMajorVersion')) < 15
    THROW 50001, 'SQL Server 2019 or later is required.', 1;
IF DB_ID(N'HospitalPatientRecords') IS NULL
    EXEC(N'CREATE DATABASE HospitalPatientRecords COLLATE Latin1_General_100_BIN2');
GO
USE HospitalPatientRecords;
GO
IF (SELECT compatibility_level FROM sys.databases WHERE database_id=DB_ID()) < 150
    ALTER DATABASE HospitalPatientRecords SET COMPATIBILITY_LEVEL = 150;
IF SCHEMA_ID(N'raw') IS NULL EXEC(N'CREATE SCHEMA raw');
IF SCHEMA_ID(N'clean') IS NULL EXEC(N'CREATE SCHEMA clean');
IF SCHEMA_ID(N'audit') IS NULL EXEC(N'CREATE SCHEMA audit');
IF SCHEMA_ID(N'report') IS NULL EXEC(N'CREATE SCHEMA report');
-- Stage CSV fields in source order. Retain decoded text, whitespace, leading zeroes and optional blanks.

IF OBJECT_ID(N'raw.patients', N'U') IS NULL
CREATE TABLE raw.patients (
    [Id] nvarchar(max) NULL,
    [BIRTHDATE] nvarchar(max) NULL,
    [DEATHDATE] nvarchar(max) NULL,
    [PREFIX] nvarchar(max) NULL,
    [FIRST] nvarchar(max) NULL,
    [LAST] nvarchar(max) NULL,
    [SUFFIX] nvarchar(max) NULL,
    [MAIDEN] nvarchar(max) NULL,
    [MARITAL] nvarchar(max) NULL,
    [RACE] nvarchar(max) NULL,
    [ETHNICITY] nvarchar(max) NULL,
    [GENDER] nvarchar(max) NULL,
    [BIRTHPLACE] nvarchar(max) NULL,
    [ADDRESS] nvarchar(max) NULL,
    [CITY] nvarchar(max) NULL,
    [STATE] nvarchar(max) NULL,
    [COUNTY] nvarchar(max) NULL,
    [ZIP] nvarchar(max) NULL,
    [LAT] nvarchar(max) NULL,
    [LON] nvarchar(max) NULL
);

IF OBJECT_ID(N'raw.encounters', N'U') IS NULL
CREATE TABLE raw.encounters (
    [Id] nvarchar(max) NULL,
    [START] nvarchar(max) NULL,
    [STOP] nvarchar(max) NULL,
    [PATIENT] nvarchar(max) NULL,
    [ORGANIZATION] nvarchar(max) NULL,
    [PAYER] nvarchar(max) NULL,
    [ENCOUNTERCLASS] nvarchar(max) NULL,
    [CODE] nvarchar(max) NULL,
    [DESCRIPTION] nvarchar(max) NULL,
    [BASE_ENCOUNTER_COST] nvarchar(max) NULL,
    [TOTAL_CLAIM_COST] nvarchar(max) NULL,
    [PAYER_COVERAGE] nvarchar(max) NULL,
    [REASONCODE] nvarchar(max) NULL,
    [REASONDESCRIPTION] nvarchar(max) NULL
);

IF OBJECT_ID(N'raw.procedures', N'U') IS NULL
CREATE TABLE raw.procedures (
    [START] nvarchar(max) NULL,
    [STOP] nvarchar(max) NULL,
    [PATIENT] nvarchar(max) NULL,
    [ENCOUNTER] nvarchar(max) NULL,
    [CODE] nvarchar(max) NULL,
    [DESCRIPTION] nvarchar(max) NULL,
    [BASE_COST] nvarchar(max) NULL,
    [REASONCODE] nvarchar(max) NULL,
    [REASONDESCRIPTION] nvarchar(max) NULL
);

IF OBJECT_ID(N'raw.payers', N'U') IS NULL
CREATE TABLE raw.payers (
    [Id] nvarchar(max) NULL,
    [NAME] nvarchar(max) NULL,
    [ADDRESS] nvarchar(max) NULL,
    [CITY] nvarchar(max) NULL,
    [STATE_HEADQUARTERED] nvarchar(max) NULL,
    [ZIP] nvarchar(max) NULL,
    [PHONE] nvarchar(max) NULL
);

IF OBJECT_ID(N'raw.organizations', N'U') IS NULL
CREATE TABLE raw.organizations (
    [Id] nvarchar(max) NULL,
    [NAME] nvarchar(max) NULL,
    [ADDRESS] nvarchar(max) NULL,
    [CITY] nvarchar(max) NULL,
    [STATE] nvarchar(max) NULL,
    [ZIP] nvarchar(max) NULL,
    [LAT] nvarchar(max) NULL,
    [LON] nvarchar(max) NULL
);

IF OBJECT_ID(N'raw.data_dictionary', N'U') IS NULL
CREATE TABLE raw.data_dictionary (
    [Table] nvarchar(max) NULL,
    [Field] nvarchar(max) NULL,
    [Description] nvarchar(max) NULL
);

-- Source ordinal metadata is separate from the original CSV columns.
IF OBJECT_ID(N'raw.SourceOrder',N'U') IS NULL
CREATE TABLE raw.SourceOrder (
    Dataset sysname NOT NULL, SourceRow bigint NOT NULL, LookupKey nvarchar(400) NOT NULL,
    PRIMARY KEY (Dataset, SourceRow)
);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'raw.SourceOrder') AND name=N'IX_SourceOrder_Lookup')
    CREATE INDEX IX_SourceOrder_Lookup ON raw.SourceOrder(Dataset, LookupKey) INCLUDE (SourceRow);
-- Record import attempts independently from clean refreshes.
IF OBJECT_ID(N'audit.ImportRun',N'U') IS NULL
CREATE TABLE audit.ImportRun (
    ImportId bigint IDENTITY PRIMARY KEY, CsvFolder nvarchar(3000) NOT NULL,
    StartedUtc datetime2(7) NOT NULL DEFAULT SYSUTCDATETIME(),
    CompletedUtc datetime2(7) NULL, Succeeded bit NULL, [Message] nvarchar(4000) NULL
);
IF OBJECT_ID(N'raw.ImportState',N'U') IS NULL
CREATE TABLE raw.ImportState (
    Singleton bit PRIMARY KEY CHECK (Singleton=1),
    ImportId bigint NOT NULL REFERENCES audit.ImportRun(ImportId)
);
IF OBJECT_ID(N'audit.RefreshRun',N'U') IS NULL
CREATE TABLE audit.RefreshRun (
    RunId bigint IDENTITY PRIMARY KEY, ImportId bigint NULL REFERENCES audit.ImportRun(ImportId),
    StartedUtc datetime2(7) NOT NULL DEFAULT SYSUTCDATETIME(), CompletedUtc datetime2(7) NULL,
    [Status] varchar(30) NOT NULL, [Message] nvarchar(4000) NULL
);
IF OBJECT_ID(N'audit.PublicationState',N'U') IS NULL
CREATE TABLE audit.PublicationState (
    Singleton bit PRIMARY KEY CHECK (Singleton=1),
    RunId bigint NOT NULL REFERENCES audit.RefreshRun(RunId)
);
IF OBJECT_ID(N'audit.CheckResult',N'U') IS NULL
CREATE TABLE audit.CheckResult (
    RunId bigint NOT NULL REFERENCES audit.RefreshRun(RunId), Phase varchar(35) NOT NULL,
    Dataset sysname NOT NULL, CheckName nvarchar(150) NOT NULL,
    IssueCount bigint NOT NULL, Severity varchar(15) NOT NULL,
    PRIMARY KEY (RunId,Phase,Dataset,CheckName)
);
IF OBJECT_ID(N'audit.MissingValue',N'U') IS NULL
CREATE TABLE audit.MissingValue (
    RunId bigint NOT NULL REFERENCES audit.RefreshRun(RunId), Phase varchar(30) NOT NULL,
    Dataset sysname NOT NULL, ColumnName sysname NOT NULL, [RowCount] bigint NOT NULL,
    MissingCount bigint NOT NULL,
    PRIMARY KEY (RunId,Phase,Dataset,ColumnName)
);
IF OBJECT_ID(N'audit.FlaggedInput',N'U') IS NULL
CREATE TABLE audit.FlaggedInput (
    FindingId bigint IDENTITY PRIMARY KEY, RunId bigint NOT NULL REFERENCES audit.RefreshRun(RunId),
    Phase varchar(35) NOT NULL, Dataset sysname NOT NULL,
    CheckName nvarchar(150) NOT NULL, RecordKey nvarchar(512) NULL, Detail nvarchar(max) NULL
);
IF OBJECT_ID(N'audit.DataSummary',N'U') IS NULL
CREATE TABLE audit.DataSummary (
    RunId bigint NOT NULL REFERENCES audit.RefreshRun(RunId), Dataset sysname NOT NULL,
    Rows_Before bigint NOT NULL, Columns_Before int NOT NULL, Missing_Before bigint NOT NULL,
    Raw_Exact_Duplicates bigint NOT NULL, Rows_After bigint NOT NULL, Missing_After bigint NOT NULL,
    PRIMARY KEY(RunId,Dataset)
);
IF OBJECT_ID(N'audit.RerunResult',N'U') IS NULL
CREATE TABLE audit.RerunResult (
    RunId bigint NOT NULL REFERENCES audit.RefreshRun(RunId), Dataset sysname NOT NULL,
    BeforeHash varbinary(32) NOT NULL, AfterHash varbinary(32) NOT NULL,
    PRIMARY KEY(RunId,Dataset)
);
PRINT 'Project database, raw tables and audit tables are ready.';
GO