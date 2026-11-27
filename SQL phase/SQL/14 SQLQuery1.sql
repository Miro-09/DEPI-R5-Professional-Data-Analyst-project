-- HospitalPatientRecords | Step 14: build the analytics model
-- Run this file in SSMS after the original cleaning step (05) publishes successfully.
-- After each later clean.Refresh, run EXEC analytics.RefreshModel; to update this model.
-- The procedure refreshes the entire analytics snapshot in one transaction.
-- Reference lookup IDs are retained across refreshes.
USE HospitalPatientRecords;
GO

IF SCHEMA_ID(N'analytics') IS NULL
    EXEC(N'CREATE SCHEMA analytics');
GO

IF OBJECT_ID(N'analytics.DimCity', N'U') IS NULL
CREATE TABLE analytics.DimCity (
    CityId int IDENTITY(1,1) NOT NULL CONSTRAINT PK_DimCity PRIMARY KEY,
    CityName nvarchar(160) COLLATE Latin1_General_100_CI_AS NOT NULL,
    StateCode nvarchar(32) NULL,
    CONSTRAINT UQ_DimCity UNIQUE (CityName, StateCode)
);

IF OBJECT_ID(N'analytics.DimPatient', N'U') IS NULL
CREATE TABLE analytics.DimPatient (
    PatientId nvarchar(128) NOT NULL CONSTRAINT PK_DimPatient PRIMARY KEY,
    PatientFullName nvarchar(1025) NOT NULL,
    BirthDate date NOT NULL,
    DeathDate date NULL,
    Gender nvarchar(512) NULL,
    MaritalStatus nvarchar(512) NULL,
    Race nvarchar(512) NULL,
    Ethnicity nvarchar(512) NULL,
    ResidenceCityId int NULL CONSTRAINT FK_DimPatient_City REFERENCES analytics.DimCity(CityId)
);

IF OBJECT_ID(N'analytics.DimOrganization', N'U') IS NULL
CREATE TABLE analytics.DimOrganization (
    OrganizationId nvarchar(128) NOT NULL CONSTRAINT PK_DimOrganization PRIMARY KEY,
    OrganizationName nvarchar(512) NULL,
    CityId int NULL CONSTRAINT FK_DimOrganization_City REFERENCES analytics.DimCity(CityId)
);

IF OBJECT_ID(N'analytics.DimPayer', N'U') IS NULL
CREATE TABLE analytics.DimPayer (
    PayerId nvarchar(128) NOT NULL CONSTRAINT PK_DimPayer PRIMARY KEY,
    PayerName nvarchar(512) NULL,
    HeadquartersCityId int NULL CONSTRAINT FK_DimPayer_City REFERENCES analytics.DimCity(CityId)
);

IF OBJECT_ID(N'analytics.DimDate', N'U') IS NULL
CREATE TABLE analytics.DimDate (
    CalendarDate date NOT NULL CONSTRAINT PK_DimDate PRIMARY KEY,
    CalendarYear smallint NOT NULL,
    CalendarQuarter tinyint NOT NULL,
    MonthNumber tinyint NOT NULL,
    MonthName nvarchar(12) NOT NULL,
    WeekdayName nvarchar(12) NOT NULL
);

IF OBJECT_ID(N'analytics.DimEncounterType', N'U') IS NULL
CREATE TABLE analytics.DimEncounterType (
    EncounterTypeId int IDENTITY(1,1) NOT NULL CONSTRAINT PK_DimEncounterType PRIMARY KEY,
    EncounterClass nvarchar(128) NULL,
    EncounterCode nvarchar(128) NULL,
    EncounterDescription nvarchar(512) NULL,
    CONSTRAINT UQ_DimEncounterType UNIQUE NONCLUSTERED (EncounterClass, EncounterCode, EncounterDescription)
);

IF OBJECT_ID(N'analytics.DimProcedureType', N'U') IS NULL
CREATE TABLE analytics.DimProcedureType (
    ProcedureTypeId int IDENTITY(1,1) NOT NULL CONSTRAINT PK_DimProcedureType PRIMARY KEY,
    ProcedureCode nvarchar(128) NULL,
    ProcedureDescription nvarchar(512) NULL,
    CONSTRAINT UQ_DimProcedureType UNIQUE NONCLUSTERED (ProcedureCode, ProcedureDescription)
);

IF OBJECT_ID(N'analytics.DimClinicalReason', N'U') IS NULL
CREATE TABLE analytics.DimClinicalReason (
    ClinicalReasonId int IDENTITY(1,1) NOT NULL CONSTRAINT PK_DimClinicalReason PRIMARY KEY,
    ReasonCode nvarchar(128) NULL,
    ReasonDescription nvarchar(512) NULL,
    CONSTRAINT UQ_DimClinicalReason UNIQUE NONCLUSTERED (ReasonCode, ReasonDescription)
);

IF OBJECT_ID(N'analytics.FactEncounter', N'U') IS NULL
CREATE TABLE analytics.FactEncounter (
    EncounterId nvarchar(128) NOT NULL CONSTRAINT PK_FactEncounter PRIMARY KEY,
    PatientId nvarchar(128) NOT NULL CONSTRAINT FK_FactEncounter_Patient REFERENCES analytics.DimPatient(PatientId),
    OrganizationId nvarchar(128) NOT NULL CONSTRAINT FK_FactEncounter_Organization REFERENCES analytics.DimOrganization(OrganizationId),
    PayerId nvarchar(128) NOT NULL CONSTRAINT FK_FactEncounter_Payer REFERENCES analytics.DimPayer(PayerId),
    EncounterTypeId int NULL CONSTRAINT FK_FactEncounter_Type REFERENCES analytics.DimEncounterType(EncounterTypeId),
    ClinicalReasonId int NULL CONSTRAINT FK_FactEncounter_Reason REFERENCES analytics.DimClinicalReason(ClinicalReasonId),
    EncounterStartUtc datetime2(7) NOT NULL,
    EncounterEndUtc datetime2(7) NOT NULL,
    EncounterDate date NOT NULL CONSTRAINT FK_FactEncounter_Date REFERENCES analytics.DimDate(CalendarDate),
    BaseEncounterCost decimal(19,2) NOT NULL,
    TotalClaimCost decimal(19,2) NOT NULL,
    PayerCoverageAmount decimal(19,2) NOT NULL
);

IF OBJECT_ID(N'analytics.FactProcedure', N'U') IS NULL
CREATE TABLE analytics.FactProcedure (
    ProcedureId bigint NOT NULL CONSTRAINT PK_FactProcedure PRIMARY KEY,
    EncounterId nvarchar(128) NOT NULL CONSTRAINT FK_FactProcedure_Encounter REFERENCES analytics.FactEncounter(EncounterId),
    ProcedureTypeId int NULL CONSTRAINT FK_FactProcedure_Type REFERENCES analytics.DimProcedureType(ProcedureTypeId),
    ClinicalReasonId int NULL CONSTRAINT FK_FactProcedure_Reason REFERENCES analytics.DimClinicalReason(ClinicalReasonId),
    ProcedureStartUtc datetime2(7) NOT NULL,
    ProcedureEndUtc datetime2(7) NOT NULL,
    ProcedureDate date NOT NULL CONSTRAINT FK_FactProcedure_Date REFERENCES analytics.DimDate(CalendarDate),
    ProcedureBaseCost decimal(19,2) NOT NULL
);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'analytics.FactProcedure') AND name = N'IX_FactProcedure_EncounterId')
    CREATE INDEX IX_FactProcedure_EncounterId ON analytics.FactProcedure(EncounterId);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'analytics.FactEncounter') AND name = N'IX_FactEncounter_EncounterDate')
    CREATE INDEX IX_FactEncounter_EncounterDate ON analytics.FactEncounter(EncounterDate);
GO

CREATE OR ALTER PROCEDURE analytics.RefreshModel
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET LANGUAGE us_english;

    IF @@TRANCOUNT <> 0
        THROW 50101, 'Run analytics.RefreshModel outside an open transaction.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @LockResult int;
        EXEC @LockResult = sys.sp_getapplock
            @Resource = N'HospitalPatientRecords.Publish',
            @LockMode = N'Exclusive',
            @LockOwner = N'Transaction',
            @LockTimeout = 60000;
        IF @LockResult < 0
            THROW 50102, 'Could not acquire the project publish lock.', 1;

        DECLARE @SourceRunId bigint = (SELECT RunId FROM audit.PublicationState WHERE Singleton = 1);
        IF @SourceRunId IS NULL
            THROW 50103, 'Run the original cleaning step (05) successfully before building analytics.', 1;

        -- Match cities by name and state. An absent city stays NULL.
        -- The source uses both Massachusetts and MA for the same state.
        WITH CitySource AS (
            SELECT 'Patient' AS Entity, Id AS EntityId, CITY AS CityName, [STATE] AS StateName
            FROM clean.patients
            UNION ALL
            SELECT 'Organization', Id, CITY, [STATE] FROM clean.organizations
            UNION ALL
            SELECT 'Payer', Id, CITY, STATE_HEADQUARTERED FROM clean.payers
        )
        SELECT Entity, EntityId, clean.TitleText(CityName) COLLATE Latin1_General_100_CI_AS AS CityName,
               CASE WHEN UPPER(StateName) = N'MASSACHUSETTS' THEN N'MA' ELSE UPPER(StateName) END AS StateCode
        INTO #CitySource
        FROM CitySource;

        INSERT analytics.DimCity (CityName, StateCode)
        SELECT DISTINCT s.CityName, s.StateCode
        FROM #CitySource s
        WHERE s.CityName IS NOT NULL
          AND NOT EXISTS (
              SELECT 1 FROM analytics.DimCity d
              WHERE d.CityName = s.CityName
                AND (d.StateCode = s.StateCode OR (d.StateCode IS NULL AND s.StateCode IS NULL))
          );

        SELECT s.Entity, s.EntityId, d.CityId
        INTO #EntityCity
        FROM #CitySource s
        LEFT JOIN analytics.DimCity d ON d.CityName = s.CityName
            AND (d.StateCode = s.StateCode OR (d.StateCode IS NULL AND s.StateCode IS NULL));

        -- Some source codes have multiple labels. Preserve each observed code/label pair.
        INSERT analytics.DimEncounterType (EncounterClass, EncounterCode, EncounterDescription)
        SELECT DISTINCT ENCOUNTERCLASS, CODE, [DESCRIPTION]
        FROM clean.encounters
        WHERE ENCOUNTERCLASS IS NOT NULL OR CODE IS NOT NULL OR [DESCRIPTION] IS NOT NULL
        EXCEPT
        SELECT EncounterClass, EncounterCode, EncounterDescription
        FROM analytics.DimEncounterType
        OPTION (MAXDOP 1);

        INSERT analytics.DimProcedureType (ProcedureCode, ProcedureDescription)
        SELECT DISTINCT CODE, [DESCRIPTION]
        FROM clean.procedures
        WHERE CODE IS NOT NULL OR [DESCRIPTION] IS NOT NULL
        EXCEPT
        SELECT ProcedureCode, ProcedureDescription
        FROM analytics.DimProcedureType
        OPTION (MAXDOP 1);

        WITH SourceReasons AS (
            SELECT REASONCODE, REASONDESCRIPTION FROM clean.encounters
            UNION
            SELECT REASONCODE, REASONDESCRIPTION FROM clean.procedures
        )
        INSERT analytics.DimClinicalReason (ReasonCode, ReasonDescription)
        SELECT REASONCODE, REASONDESCRIPTION
        FROM SourceReasons
        WHERE REASONCODE IS NOT NULL OR REASONDESCRIPTION IS NOT NULL
        EXCEPT
        SELECT ReasonCode, ReasonDescription
        FROM analytics.DimClinicalReason
        OPTION (MAXDOP 1);

        DELETE FROM analytics.FactProcedure;
        DELETE FROM analytics.FactEncounter;
        DELETE FROM analytics.DimPatient;
        DELETE FROM analytics.DimPayer;
        DELETE FROM analytics.DimOrganization;
        DELETE FROM analytics.DimDate;

        INSERT analytics.DimPatient
            (PatientId, PatientFullName, BirthDate, DeathDate, Gender, MaritalStatus, Race, Ethnicity, ResidenceCityId)
        SELECT p.Id, p.FULL_NAME, CONVERT(date, p.BIRTHDATE), CONVERT(date, p.DEATHDATE),
               p.GENDER, p.MARITAL, p.RACE, p.ETHNICITY, c.CityId
        FROM clean.patients p
        JOIN #EntityCity c ON c.Entity = 'Patient' AND c.EntityId = p.Id;

        INSERT analytics.DimOrganization (OrganizationId, OrganizationName, CityId)
        SELECT o.Id, o.NAME, c.CityId
        FROM clean.organizations o
        JOIN #EntityCity c ON c.Entity = 'Organization' AND c.EntityId = o.Id;

        INSERT analytics.DimPayer (PayerId, PayerName, HeadquartersCityId)
        SELECT y.Id, y.NAME, c.CityId
        FROM clean.payers y
        JOIN #EntityCity c ON c.Entity = 'Payer' AND c.EntityId = y.Id;

        -- Cover both event tables, including procedure dates outside the encounter calendar.
        DECLARE @FirstDate date, @LastDate date;
        WITH DateBounds AS (
            SELECT MIN([Date]) AS FirstDate, MAX([Date]) AS LastDate FROM clean.Calendar
            UNION ALL
            SELECT MIN(PROCEDURE_DATE), MAX(CONVERT(date, [STOP])) FROM clean.procedures
        )
        SELECT @FirstDate = MIN(FirstDate), @LastDate = MAX(LastDate) FROM DateBounds;

        WITH Dates AS (
            SELECT @FirstDate AS CalendarDate WHERE @FirstDate IS NOT NULL
            UNION ALL
            SELECT DATEADD(day, 1, CalendarDate) FROM Dates WHERE CalendarDate < @LastDate
        )
        INSERT analytics.DimDate (CalendarDate, CalendarYear, CalendarQuarter, MonthNumber, MonthName, WeekdayName)
        SELECT CalendarDate, YEAR(CalendarDate), DATEPART(quarter, CalendarDate),
               MONTH(CalendarDate), DATENAME(month, CalendarDate), DATENAME(weekday, CalendarDate)
        FROM Dates
        OPTION (MAXRECURSION 0);

        INSERT analytics.FactEncounter (
            EncounterId, PatientId, OrganizationId, PayerId, EncounterTypeId, ClinicalReasonId,
            EncounterStartUtc, EncounterEndUtc, EncounterDate, BaseEncounterCost, TotalClaimCost, PayerCoverageAmount
        )
        SELECT e.Id, e.PATIENT, e.ORGANIZATION, e.PAYER, t.EncounterTypeId, r.ClinicalReasonId,
               e.[START], e.[STOP], e.ENCOUNTER_DATE, e.BASE_ENCOUNTER_COST, e.TOTAL_CLAIM_COST, e.PAYER_COVERAGE
        FROM clean.encounters e
        LEFT JOIN analytics.DimEncounterType t
            ON (t.EncounterClass = e.ENCOUNTERCLASS OR (t.EncounterClass IS NULL AND e.ENCOUNTERCLASS IS NULL))
           AND (t.EncounterCode = e.CODE OR (t.EncounterCode IS NULL AND e.CODE IS NULL))
           AND (t.EncounterDescription = e.[DESCRIPTION] OR (t.EncounterDescription IS NULL AND e.[DESCRIPTION] IS NULL))
        LEFT JOIN analytics.DimClinicalReason r
            ON (r.ReasonCode = e.REASONCODE OR (r.ReasonCode IS NULL AND e.REASONCODE IS NULL))
           AND (r.ReasonDescription = e.REASONDESCRIPTION OR (r.ReasonDescription IS NULL AND e.REASONDESCRIPTION IS NULL))
           OPTION (MAXDOP 1);

        INSERT analytics.FactProcedure (
            ProcedureId, EncounterId, ProcedureTypeId, ClinicalReasonId,
            ProcedureStartUtc, ProcedureEndUtc, ProcedureDate, ProcedureBaseCost
        )
        SELECT p.ProcedureId, p.ENCOUNTER, t.ProcedureTypeId, r.ClinicalReasonId,
               p.[START], p.[STOP], p.PROCEDURE_DATE, p.BASE_COST
        FROM clean.procedures p
        LEFT JOIN analytics.DimProcedureType t
            ON (t.ProcedureCode = p.CODE OR (t.ProcedureCode IS NULL AND p.CODE IS NULL))
           AND (t.ProcedureDescription = p.[DESCRIPTION] OR (t.ProcedureDescription IS NULL AND p.[DESCRIPTION] IS NULL))
        LEFT JOIN analytics.DimClinicalReason r
            ON (r.ReasonCode = p.REASONCODE OR (r.ReasonCode IS NULL AND p.REASONCODE IS NULL))
           AND (r.ReasonDescription = p.REASONDESCRIPTION OR (r.ReasonDescription IS NULL AND p.REASONDESCRIPTION IS NULL))
           OPTION (MAXDOP 1);

        IF (SELECT COUNT_BIG(*) FROM analytics.DimPatient) <> (SELECT COUNT_BIG(*) FROM clean.patients)
           OR (SELECT COUNT_BIG(*) FROM analytics.DimOrganization) <> (SELECT COUNT_BIG(*) FROM clean.organizations)
           OR (SELECT COUNT_BIG(*) FROM analytics.DimPayer) <> (SELECT COUNT_BIG(*) FROM clean.payers)
           OR (SELECT COUNT_BIG(*) FROM analytics.FactEncounter) <> (SELECT COUNT_BIG(*) FROM clean.encounters)
           OR (SELECT COUNT_BIG(*) FROM analytics.FactProcedure) <> (SELECT COUNT_BIG(*) FROM clean.procedures)
            THROW 50104, 'Analytics counts differ from the clean source.', 1;

        IF EXISTS (
            SELECT SUM(BaseEncounterCost), SUM(TotalClaimCost), SUM(PayerCoverageAmount) FROM analytics.FactEncounter
            EXCEPT
            SELECT SUM(BASE_ENCOUNTER_COST), SUM(TOTAL_CLAIM_COST), SUM(PAYER_COVERAGE) FROM clean.encounters
        ) OR EXISTS (
            SELECT SUM(ProcedureBaseCost) FROM analytics.FactProcedure
            EXCEPT
            SELECT SUM(BASE_COST) FROM clean.procedures
        )
            THROW 50105, 'Analytics monetary totals differ from the clean source.', 1;

        IF EXISTS (
            SELECT 1 FROM analytics.FactEncounter f JOIN clean.encounters s ON s.Id = f.EncounterId
            WHERE (f.EncounterTypeId IS NULL AND (s.ENCOUNTERCLASS IS NOT NULL OR s.CODE IS NOT NULL OR s.[DESCRIPTION] IS NOT NULL))
               OR (f.ClinicalReasonId IS NULL AND (s.REASONCODE IS NOT NULL OR s.REASONDESCRIPTION IS NOT NULL))
        ) OR EXISTS (
            SELECT 1 FROM analytics.FactProcedure f JOIN clean.procedures s ON s.ProcedureId = f.ProcedureId
            WHERE (f.ProcedureTypeId IS NULL AND (s.CODE IS NOT NULL OR s.[DESCRIPTION] IS NOT NULL))
               OR (f.ClinicalReasonId IS NULL AND (s.REASONCODE IS NOT NULL OR s.REASONDESCRIPTION IS NOT NULL))
        )
            THROW 50106, 'A populated clinical lookup did not resolve.', 1;

        COMMIT TRANSACTION;

        SELECT @SourceRunId AS CleanRunId, 'PASSED' AS ModelStatus;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

EXEC analytics.RefreshModel;
GO

-- Example: encounter counts and claim amounts by year and patient city.
-- Procedure counts can be joined after grouping FactProcedure by EncounterId.
SELECT d.CalendarYear, c.CityName, c.StateCode,
       COUNT_BIG(*) AS EncounterCount,
       SUM(e.TotalClaimCost) AS TotalClaimCost,
       SUM(e.PayerCoverageAmount) AS PayerCoverageAmount,
       SUM(e.TotalClaimCost - e.PayerCoverageAmount) AS PatientPayAmount
FROM analytics.FactEncounter e
JOIN analytics.DimDate d ON d.CalendarDate = e.EncounterDate
JOIN analytics.DimPatient p ON p.PatientId = e.PatientId
LEFT JOIN analytics.DimCity c ON c.CityId = p.ResidenceCityId
GROUP BY d.CalendarYear, c.CityName, c.StateCode
ORDER BY d.CalendarYear, EncounterCount DESC, c.CityName, c.StateCode;
GO

