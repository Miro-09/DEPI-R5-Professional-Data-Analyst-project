-- Cell 03: Create cleaning functions and the relational model
-- Run in HospitalPatientRecords. Messages confirm that the model and helper functions are ready. No edits.
-- A separate SSMS query tab is fine. Execute the entire cell, including any GO lines.

USE HospitalPatientRecords;
GO

-- Match the default pandas CSV missing-value vocabulary, including empty fields.
CREATE OR ALTER FUNCTION raw.PandasNull(@s nvarchar(max))
RETURNS nvarchar(max)
AS
BEGIN
    RETURN CASE WHEN @s IS NULL OR (DATALENGTH(@s)=0) OR
        (DATALENGTH(@s)=DATALENGTH(RTRIM(@s)) AND @s COLLATE Latin1_General_100_BIN2 IN
        (N'#N/A',N'#N/A N/A',N'#NA',N'-1.#IND',N'-1.#QNAN',N'-NaN',N'-nan',N'1.#IND',
         N'1.#QNAN',N'<NA>',N'N/A',N'NA',N'NULL',N'NaN',N'None',N'n/a',N'nan',N'null'))
        THEN NULL ELSE @s END;
END;
GO
-- Match the notebook's whitespace normalization and title casing for geographic names.
CREATE OR ALTER FUNCTION clean.NormalizeText(@s nvarchar(max))
RETURNS nvarchar(max)
AS
BEGIN
    DECLARE @ws nvarchar(40) = NCHAR(9)+NCHAR(10)+NCHAR(11)+NCHAR(12)+NCHAR(13)
        +NCHAR(28)+NCHAR(29)+NCHAR(30)+NCHAR(31)+NCHAR(133)+NCHAR(160)+NCHAR(5760)
        +NCHAR(8192)+NCHAR(8193)+NCHAR(8194)+NCHAR(8195)+NCHAR(8196)+NCHAR(8197)
        +NCHAR(8198)+NCHAR(8199)+NCHAR(8200)+NCHAR(8201)+NCHAR(8202)
        +NCHAR(8232)+NCHAR(8233)+NCHAR(8239)+NCHAR(8287)+NCHAR(12288);
    SET @s=TRIM(TRANSLATE(@s,@ws,REPLICATE(N' ',LEN(@ws))));
    WHILE CHARINDEX(N'  ',@s)>0 SET @s=REPLACE(@s,N'  ',N' ');
    RETURN NULLIF(@s,N'');
END;
GO
CREATE OR ALTER FUNCTION clean.TitleText(@s nvarchar(max))
RETURNS nvarchar(max)
AS
BEGIN
    IF @s IS NULL RETURN NULL;
    DECLARE @i int=1,@isWord bit=0,@ch nvarchar(2),@lo nvarchar(2),@hi nvarchar(2),@result nvarchar(max)=N'';
    WHILE @i<=LEN(@s)
    BEGIN
        SET @ch=SUBSTRING(@s,@i,1);
        SET @lo=LOWER(@ch COLLATE Latin1_General_100_CI_AS_SC);
        SET @hi=UPPER(@ch COLLATE Latin1_General_100_CI_AS_SC);
        SET @result+=CASE WHEN @isWord=1 THEN @lo ELSE @hi END;
        SET @isWord=CASE WHEN @lo COLLATE Latin1_General_100_BIN2 <> @hi THEN 1 ELSE 0 END;
        SET @i+=1;
    END;
    RETURN @result;
END;
GO
-- Remove a terminal .0 only, then left-pad postal codes without truncation.
CREATE OR ALTER FUNCTION clean.TextCode(@s nvarchar(max),@width int)
RETURNS nvarchar(max)
AS
BEGIN
    IF @s IS NULL RETURN NULL;
    -- Strip before removing the suffix. Collapse internal whitespace later, as in the notebook.
    DECLARE @ws nvarchar(40) = NCHAR(9)+NCHAR(10)+NCHAR(11)+NCHAR(12)+NCHAR(13)
        +NCHAR(28)+NCHAR(29)+NCHAR(30)+NCHAR(31)+NCHAR(133)+NCHAR(160)+NCHAR(5760)
        +NCHAR(8192)+NCHAR(8193)+NCHAR(8194)+NCHAR(8195)+NCHAR(8196)+NCHAR(8197)
        +NCHAR(8198)+NCHAR(8199)+NCHAR(8200)+NCHAR(8201)+NCHAR(8202)
        +NCHAR(8232)+NCHAR(8233)+NCHAR(8239)+NCHAR(8287)+NCHAR(12288)+N' ';
    SET @s=TRIM(@ws FROM @s);
    IF RIGHT(@s,2)=N'.0' SET @s=LEFT(@s,LEN(@s)-2);
    IF DATALENGTH(@s)=0 RETURN NULL;
    IF LEN(@s)<@width
    BEGIN
        IF LEFT(@s,1) IN (N'+',N'-')
            SET @s=LEFT(@s,1)+REPLICATE(N'0',@width-LEN(@s))+SUBSTRING(@s,2,2147483647);
        ELSE SET @s=REPLICATE(N'0',@width-LEN(@s))+@s;
    END;
    RETURN clean.NormalizeText(@s);
END;
GO
-- Convert ISO timestamps to UTC before stripping the offset. Date-only values are midnight.
CREATE OR ALTER FUNCTION clean.UtcDateTime(@s nvarchar(max))
RETURNS datetime2(7)
AS
BEGIN
    SET @s=clean.NormalizeText(@s);
    IF LEN(@s)=10 RETURN CONVERT(datetime2(7),TRY_CONVERT(date,@s,23));
    RETURN CONVERT(datetime2(7),SWITCHOFFSET(TRY_CONVERT(datetimeoffset(7),@s,127),'+00:00'));
END;
GO
-- Completed years by month and day, including the notebook's leap birthday rule.
CREATE OR ALTER FUNCTION clean.CompletedYears(@birth datetime2(7),@asof datetime2(7))
RETURNS int
AS
BEGIN
    RETURN YEAR(@asof)-YEAR(@birth) -
        CASE WHEN 100*MONTH(@asof)+DAY(@asof)<100*MONTH(@birth)+DAY(@birth) THEN 1 ELSE 0 END;
END;
GO
CREATE OR ALTER FUNCTION clean.AgeGroup(@age int,@maximum int)
RETURNS nvarchar(10)
AS
BEGIN
    RETURN CASE WHEN @age BETWEEN 0 AND 17 THEN N'0-17'
        WHEN @age BETWEEN 18 AND 34 THEN N'18-34' WHEN @age BETWEEN 35 AND 49 THEN N'35-49'
        WHEN @age BETWEEN 50 AND 64 THEN N'50-64' WHEN @age BETWEEN 65 AND 79 THEN N'65-79'
        WHEN @age BETWEEN 80 AND @maximum THEN N'80+' END;
END;
GO
-- Parse the final physical record if the bulk reader requires a closing newline.
-- All supplied records occupy one physical line. This parser supports commas and escaped quotes.
CREATE OR ALTER FUNCTION raw.CsvRecord(@line nvarchar(max))
RETURNS @field TABLE (Ordinal int PRIMARY KEY, FieldValue nvarchar(max) NULL)
AS
BEGIN
    DECLARE @i int=1,@end int=DATALENGTH(@line)/2,@ordinal int=1,@quoted bit=0,
            @closed bit=0,@ch nchar(1),@v nvarchar(max)=N'';
    WHILE @i<=@end
    BEGIN
        SET @ch=SUBSTRING(@line,@i,1);
        IF @quoted=1 AND @ch=N'"'
        BEGIN
            IF SUBSTRING(@line,@i+1,1)=N'"' BEGIN SET @v+=N'"'; SET @i+=1; END
            ELSE BEGIN SET @quoted=0; SET @closed=1; END;
        END
        ELSE IF @quoted=0 AND @ch=N','
        BEGIN
            INSERT @field VALUES (@ordinal,CASE WHEN DATALENGTH(@v)=0 THEN NULL ELSE @v END);
            SET @ordinal+=1; SET @v=N''; SET @closed=0;
        END
        ELSE IF @quoted=0 AND @closed=0 AND @ch=N'"' AND DATALENGTH(@v)=0 SET @quoted=1;
        ELSE IF @closed=1 BEGIN DELETE FROM @field; RETURN; END
        ELSE SET @v+=@ch;
        SET @i+=1;
    END;
    IF @quoted=1 BEGIN DELETE FROM @field; RETURN; END;
    INSERT @field VALUES (@ordinal,CASE WHEN DATALENGTH(@v)=0 THEN NULL ELSE @v END);
    RETURN;
END;
GO

-- Define typed clean tables. Keys retain source text; dates are UTC stored without an offset.

IF OBJECT_ID(N'clean.patients',N'U') IS NULL
CREATE TABLE clean.patients (
    [Id] nvarchar(128) NOT NULL,
    [BIRTHDATE] datetime2(7) NOT NULL,
    [DEATHDATE] datetime2(7) NULL,
    [PREFIX] nvarchar(512) NULL,
    [FIRST] nvarchar(512) NULL,
    [LAST] nvarchar(512) NULL,
    [SUFFIX] nvarchar(512) NULL,
    [MAIDEN] nvarchar(512) NULL,
    [MARITAL] nvarchar(512) NULL,
    [RACE] nvarchar(512) NULL,
    [ETHNICITY] nvarchar(512) NULL,
    [GENDER] nvarchar(512) NULL,
    [BIRTHPLACE] nvarchar(512) NULL,
    [ADDRESS] nvarchar(512) NULL,
    [CITY] nvarchar(512) NULL,
    [STATE] nvarchar(512) NULL,
    [COUNTY] nvarchar(512) NULL,
    [ZIP] nvarchar(512) NULL,
    [LAT] float NULL,
    [LON] float NULL,
    [FULL_NAME] nvarchar(1025) NOT NULL,
    [IS_DECEASED] bit NOT NULL,
    [AGE] int NOT NULL,
    [FLAG_INVALID_AGE] bit NOT NULL,
    [AGE_GROUP] nvarchar(10) NULL,
    CONSTRAINT PK_patients PRIMARY KEY (Id)
);

IF OBJECT_ID(N'clean.payers',N'U') IS NULL
CREATE TABLE clean.payers (
    [Id] nvarchar(128) NOT NULL,
    [NAME] nvarchar(512) NULL,
    [ADDRESS] nvarchar(512) NULL,
    [CITY] nvarchar(512) NULL,
    [STATE_HEADQUARTERED] nvarchar(512) NULL,
    [ZIP] nvarchar(512) NULL,
    [PHONE] nvarchar(512) NULL,
    CONSTRAINT PK_payers PRIMARY KEY (Id)
);

IF OBJECT_ID(N'clean.organizations',N'U') IS NULL
CREATE TABLE clean.organizations (
    [Id] nvarchar(128) NOT NULL,
    [NAME] nvarchar(512) NULL,
    [ADDRESS] nvarchar(512) NULL,
    [CITY] nvarchar(512) NULL,
    [STATE] nvarchar(512) NULL,
    [ZIP] nvarchar(512) NULL,
    [LAT] float NULL,
    [LON] float NULL,
    CONSTRAINT PK_organizations PRIMARY KEY (Id)
);

IF OBJECT_ID(N'clean.encounters',N'U') IS NULL
CREATE TABLE clean.encounters (
    [Id] nvarchar(128) NOT NULL,
    [START] datetime2(7) NOT NULL,
    [STOP] datetime2(7) NOT NULL,
    [PATIENT] nvarchar(128) NOT NULL,
    [ORGANIZATION] nvarchar(128) NOT NULL,
    [PAYER] nvarchar(128) NOT NULL,
    [ENCOUNTERCLASS] nvarchar(512) NULL,
    [CODE] nvarchar(512) NULL,
    [DESCRIPTION] nvarchar(512) NULL,
    [BASE_ENCOUNTER_COST] decimal(19,2) NOT NULL,
    [TOTAL_CLAIM_COST] decimal(19,2) NOT NULL,
    [PAYER_COVERAGE] decimal(19,2) NOT NULL,
    [REASONCODE] nvarchar(512) NULL,
    [REASONDESCRIPTION] nvarchar(512) NULL,
    [ENCOUNTER_DATE] date NOT NULL,
    [YEAR] int NOT NULL,
    [MONTH] int NOT NULL,
    [MONTH_NAME] nvarchar(12) NOT NULL,
    [DAY_OF_WEEK] nvarchar(12) NOT NULL,
    [HOUR] int NOT NULL,
    [DURATION_MIN] float NOT NULL,
    [PAYER_NAME] nvarchar(512) NULL,
    [IS_INSURED] bit NOT NULL,
    [PATIENT_PAYS] decimal(19,2) NOT NULL,
    [COVERAGE_RATE] decimal(22,16) NULL,
    [AGE_AT_ENCOUNTER] int NOT NULL,
    [PROCEDURE_COUNT] bigint NOT NULL,
    [FLAG_BEFORE_BIRTH] bit NOT NULL,
    [FLAG_AFTER_DEATH] bit NOT NULL,
    [FLAG_INVALID_TIME] bit NOT NULL,
    [FLAG_ZERO_COST] bit NOT NULL,
    [FLAG_NEGATIVE_COST] bit NOT NULL,
    [FLAG_COVERAGE_GT_COST] bit NOT NULL,
    [FLAG_COST_OUTLIER] bit NOT NULL,
    [FLAG_EXTREME_DURATION] bit NOT NULL,
    [COST_LOG] float NOT NULL,
    [SourceRow] bigint NOT NULL,
    CONSTRAINT PK_encounters PRIMARY KEY (Id),
    CONSTRAINT UQ_encounter_patient UNIQUE (Id,PATIENT),
    CONSTRAINT FK_encounter_patient FOREIGN KEY (PATIENT) REFERENCES clean.patients(Id),
    CONSTRAINT FK_encounter_payer FOREIGN KEY (PAYER) REFERENCES clean.payers(Id),
    CONSTRAINT FK_encounter_organization FOREIGN KEY (ORGANIZATION) REFERENCES clean.organizations(Id)
);

IF OBJECT_ID(N'clean.procedures',N'U') IS NULL
CREATE TABLE clean.procedures (
    [START] datetime2(7) NOT NULL,
    [STOP] datetime2(7) NOT NULL,
    [PATIENT] nvarchar(128) NOT NULL,
    [ENCOUNTER] nvarchar(128) NOT NULL,
    [CODE] nvarchar(512) NULL,
    [DESCRIPTION] nvarchar(512) NULL,
    [BASE_COST] decimal(19,2) NOT NULL,
    [REASONCODE] nvarchar(512) NULL,
    [REASONDESCRIPTION] nvarchar(512) NULL,
    [ProcedureId] bigint NOT NULL,
    [PROCEDURE_DATE] date NOT NULL,
    [YEAR] int NOT NULL,
    [DURATION_MIN] float NOT NULL,
    [FLAG_INVALID_TIME] bit NOT NULL,
    [FLAG_NEGATIVE_COST] bit NOT NULL,
    [FLAG_PATIENT_MISMATCH] bit NOT NULL,
    [FLAG_OUTSIDE_ENCOUNTER] bit NOT NULL,
    [ENCOUNTER_START] datetime2(7) NOT NULL,
    [ENCOUNTER_STOP] datetime2(7) NOT NULL,
    [FLAG_BEFORE_ENCOUNTER] bit NOT NULL,
    [FLAG_AFTER_ENCOUNTER] bit NOT NULL,
    [HOURS_BEFORE_ENCOUNTER] float NOT NULL,
    [HOURS_AFTER_ENCOUNTER] float NOT NULL,
    [FLAG_COST_OUTLIER] bit NOT NULL,
    CONSTRAINT PK_procedures PRIMARY KEY (ProcedureId),
    CONSTRAINT FK_procedure_encounter_patient
        FOREIGN KEY (ENCOUNTER, PATIENT)
        REFERENCES clean.encounters(Id, PATIENT)
);

-- Calendar and access paths for reporting and foreign-key joins.
IF OBJECT_ID(N'clean.Calendar',N'U') IS NULL
CREATE TABLE clean.Calendar (
    [Date] date NOT NULL CONSTRAINT PK_Calendar PRIMARY KEY,
    [Day] int NOT NULL, DayName nvarchar(12) NOT NULL, [Month] nvarchar(12) NOT NULL,
    Quarter char(2) NOT NULL, [Year] int NOT NULL
);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'clean.encounters') AND name=N'IX_encounters_Start')
    CREATE INDEX IX_encounters_Start ON clean.encounters([START]) INCLUDE (ENCOUNTERCLASS, PATIENT, PAYER, TOTAL_CLAIM_COST, PAYER_COVERAGE);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'clean.encounters') AND name=N'IX_encounters_Patient')
    CREATE INDEX IX_encounters_Patient ON clean.encounters(PATIENT,[START]);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'clean.encounters') AND name=N'IX_encounters_Payer')
    CREATE INDEX IX_encounters_Payer ON clean.encounters(PAYER,[START]);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'clean.encounters') AND name=N'IX_encounters_Organization')
    CREATE INDEX IX_encounters_Organization ON clean.encounters(ORGANIZATION);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'clean.procedures') AND name=N'IX_procedures_Encounter')
    CREATE INDEX IX_procedures_Encounter ON clean.procedures(ENCOUNTER,PATIENT);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'clean.procedures') AND name=N'IX_procedures_Patient')
    CREATE INDEX IX_procedures_Patient ON clean.procedures(PATIENT);

PRINT 'Cleaning functions and clean relational model are ready.';
GO

USE HospitalPatientRecords;
GO

ALTER TABLE clean.procedures
    DROP CONSTRAINT IF EXISTS FK_procedure_patient;
GO