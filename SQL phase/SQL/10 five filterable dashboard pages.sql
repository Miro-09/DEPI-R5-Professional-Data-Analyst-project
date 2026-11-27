-- Cell 11: Run the five filterable dashboard pages
-- Run in HospitalPatientRecords. The final batch runs all five pages. Edit the example calls to filter by dates, class, gender, payer or focus. Results include focus options, KPIs and page data.
-- A separate SSMS query tab is fine. Execute the entire cell, including any GO lines.

USE HospitalPatientRecords;
GO

-- Use encounter age bins capped at 120 for the dashboard. Patient features cap their final bin at 200.
CREATE OR ALTER FUNCTION report.FilterEncounters(
    @StartDate date,@EndDate date,@EncounterClass nvarchar(512),@Gender nvarchar(512),@Payer nvarchar(512),
    @Page varchar(12),@Focus nvarchar(512)
)
RETURNS TABLE
AS RETURN
(
    SELECT e.Id,e.SourceRow,e.[START],e.ENCOUNTER_DATE,e.PATIENT,e.ENCOUNTERCLASS,p.GENDER,a.AGE_GROUP,
           e.AGE_AT_ENCOUNTER,e.REASONDESCRIPTION,e.PAYER_NAME,e.TOTAL_CLAIM_COST,e.PAYER_COVERAGE,e.PATIENT_PAYS,
           e.COVERAGE_RATE,e.DURATION_MIN,e.[YEAR],e.[MONTH],e.MONTH_NAME,e.[HOUR]
    FROM clean.encounters e JOIN clean.patients p ON p.Id=e.PATIENT
    CROSS APPLY (VALUES(clean.AgeGroup(e.AGE_AT_ENCOUNTER,120))) a(AGE_GROUP)
    WHERE (@StartDate IS NULL OR e.ENCOUNTER_DATE>=@StartDate)
      AND (@EndDate IS NULL OR e.ENCOUNTER_DATE<=@EndDate)
      AND (NULLIF(@EncounterClass,N'') IS NULL OR @EncounterClass=N'All' OR e.ENCOUNTERCLASS=@EncounterClass)
      AND (NULLIF(@Gender,N'') IS NULL OR @Gender=N'All' OR p.GENDER=@Gender)
      AND (NULLIF(@Payer,N'') IS NULL OR @Payer=N'All' OR e.PAYER_NAME=@Payer)
      AND (NULLIF(@Focus,N'') IS NULL OR @Focus=N'All' OR @Focus=CASE LOWER(@Page)
          WHEN 'overview' THEN e.ENCOUNTERCLASS WHEN 'patients' THEN a.AGE_GROUP
          WHEN 'clinical' THEN e.REASONDESCRIPTION WHEN 'finance' THEN e.PAYER_NAME WHEN 'trends' THEN e.MONTH_NAME END)
);
GO
-- The five page cards always return a row. Monetary values remain exact cents in SQL.
CREATE OR ALTER FUNCTION report.DashboardKpis(
    @StartDate date,@EndDate date,@EncounterClass nvarchar(512),@Gender nvarchar(512),@Payer nvarchar(512),
    @Page varchar(12),@Focus nvarchar(512)
)
RETURNS TABLE
AS RETURN
(
    SELECT COUNT_BIG(*) AS EncounterCount,COUNT(DISTINCT PATIENT) AS UniquePatients,
        COALESCE(SUM(TOTAL_CLAIM_COST),0) AS TotalClaims,COALESCE(AVG(TOTAL_CLAIM_COST),0) AS AvgClaimPerEncounter,
        COALESCE(SUM(PAYER_COVERAGE),0) AS PayerCovered,
        COALESCE(CONVERT(decimal(22,16),CONVERT(decimal(32,15),SUM(PAYER_COVERAGE))/
            NULLIF(CONVERT(decimal(19,2),SUM(TOTAL_CLAIM_COST)),0)),0) AS OverallCoverageRate,
        AVG(COVERAGE_RATE) AS MeanEncounterCoverageRate,
        COALESCE(SUM(PATIENT_PAYS),0) AS OutOfPocket,COALESCE(AVG(PATIENT_PAYS),0) AS AvgOutOfPocket,
        COALESCE(AVG(DURATION_MIN),0) AS AvgDurationMinutes
    FROM report.FilterEncounters(@StartDate,@EndDate,@EncounterClass,@Gender,@Payer,@Page,@Focus)
);
GO
CREATE OR ALTER PROCEDURE report.Dashboard
    @Page varchar(12)='overview',@StartDate date=NULL,@EndDate date=NULL,
    @EncounterClass nvarchar(512)=N'All',@Gender nvarchar(512)=N'All',
    @Payer nvarchar(512)=N'All',@Focus nvarchar(512)=N'All'
AS
BEGIN
    SET NOCOUNT ON;
    SET @Page=LOWER(@Page);
    IF @Page IS NULL OR @Page NOT IN ('overview','patients','clinical','finance','trends')
        THROW 50020,'Use overview, patients, clinical, finance or trends.',1;

    -- Focus options follow the global filters, with the top 20 non-null reasons for Clinical.
    SELECT * INTO #global FROM report.FilterEncounters(@StartDate,@EndDate,@EncounterClass,@Gender,@Payer,@Page,NULL);
    CREATE TABLE #options (FocusValue nvarchar(512) COLLATE DATABASE_DEFAULT NOT NULL);
    -- Use a nonunique heap for potentially long reason values and deduplicate in the selection.
    INSERT #options (FocusValue)
    SELECT TOP (CASE WHEN @Page='clinical' THEN 20 ELSE 2147483647 END) x.FocusValue
    FROM #global g
    CROSS APPLY (VALUES(CASE @Page WHEN 'overview' THEN g.ENCOUNTERCLASS WHEN 'patients' THEN g.AGE_GROUP
        WHEN 'clinical' THEN g.REASONDESCRIPTION WHEN 'finance' THEN g.PAYER_NAME WHEN 'trends' THEN g.MONTH_NAME END)) x(FocusValue)
    WHERE x.FocusValue IS NOT NULL AND x.FocusValue<>N'All'
    GROUP BY x.FocusValue ORDER BY COUNT_BIG(*) DESC,MIN(g.SourceRow),x.FocusValue;
    -- The notebook resets a focus selection that disappeared after changing global filters.
    IF @Focus IS NULL OR @Focus=N'' OR NOT EXISTS (SELECT 1 FROM #options WHERE FocusValue=@Focus) SET @Focus=N'All';
    SELECT @Page AS PageName,@Focus AS ActiveFocus,COUNT_BIG(*) AS GlobalFilterRows FROM #global;
    SELECT FocusValue FROM (SELECT 0 AS SortGroup,N'All' AS FocusValue UNION ALL
                            SELECT 1,FocusValue FROM #options) opts ORDER BY SortGroup,FocusValue;

    -- Materialize the page rows once, so all the returned charts use the same set.
    SELECT * INTO #page FROM #global g
    WHERE @Focus=N'All' OR @Focus=CASE @Page WHEN 'overview' THEN g.ENCOUNTERCLASS WHEN 'patients' THEN g.AGE_GROUP
        WHEN 'clinical' THEN g.REASONDESCRIPTION WHEN 'finance' THEN g.PAYER_NAME WHEN 'trends' THEN g.MONTH_NAME END;
    SELECT COUNT_BIG(*) AS EncounterCount,COUNT(DISTINCT PATIENT) AS UniquePatients,
        COALESCE(SUM(TOTAL_CLAIM_COST),0) AS TotalClaims,COALESCE(AVG(TOTAL_CLAIM_COST),0) AS AvgClaimPerEncounter,
        COALESCE(SUM(PAYER_COVERAGE),0) AS PayerCovered,
        COALESCE(CONVERT(decimal(22,16),CONVERT(decimal(32,15),SUM(PAYER_COVERAGE))/
            NULLIF(CONVERT(decimal(19,2),SUM(TOTAL_CLAIM_COST)),0)),0) AS OverallCoverageRate,
        AVG(COVERAGE_RATE) AS MeanEncounterCoverageRate,
        COALESCE(SUM(PATIENT_PAYS),0) AS OutOfPocket,COALESCE(AVG(PATIENT_PAYS),0) AS AvgOutOfPocket,
        COALESCE(AVG(DURATION_MIN),0) AS AvgDurationMinutes,
        CASE WHEN COUNT_BIG(*)=0 THEN N'No records match the selected filters.' END AS EmptyMessage
    FROM #page;

    IF @Page='overview'
    BEGIN
        -- The notebook title says latest, but executable code uses the first ten source rows.
        SELECT ENCOUNTERCLASS,COUNT_BIG(*) AS Encounters FROM #page WHERE ENCOUNTERCLASS IS NOT NULL
        GROUP BY ENCOUNTERCLASS ORDER BY Encounters DESC,MIN(SourceRow),ENCOUNTERCLASS;
        SELECT ENCOUNTER_DATE,COUNT_BIG(*) AS Encounters FROM #page GROUP BY ENCOUNTER_DATE ORDER BY ENCOUNTER_DATE;
        SELECT TOP(8) REASONDESCRIPTION,COUNT_BIG(*) AS Encounters FROM #page WHERE REASONDESCRIPTION IS NOT NULL
        GROUP BY REASONDESCRIPTION ORDER BY Encounters DESC,MIN(SourceRow),REASONDESCRIPTION;
        SELECT TOP(10) Id,CONCAT(LEFT(Id,8),N'...') AS DisplayId,[START],ENCOUNTER_DATE,ENCOUNTERCLASS,PATIENT,PAYER_NAME,TOTAL_CLAIM_COST
        FROM #page ORDER BY SourceRow,Id;
    END
    ELSE IF @Page='patients'
    BEGIN
        -- These gender and age charts count encounters. The Patients label in the age chart is misleading.
        SELECT GENDER,COUNT_BIG(*) AS Encounters FROM #page WHERE GENDER IS NOT NULL
        GROUP BY GENDER ORDER BY Encounters DESC,MIN(SourceRow),GENDER;
        SELECT AGE_GROUP,COUNT_BIG(*) AS Encounters FROM #page WHERE AGE_GROUP IS NOT NULL
        GROUP BY AGE_GROUP ORDER BY Encounters DESC,MIN(SourceRow),AGE_GROUP;
        SELECT Id,AGE_AT_ENCOUNTER,TOTAL_CLAIM_COST,GENDER FROM #page ORDER BY SourceRow,Id;
    END
    ELSE IF @Page='clinical'
    BEGIN
        -- Clinical has separate top tens by frequency and by mean cost.
        SELECT TOP(10) REASONDESCRIPTION,COUNT_BIG(*) AS Encounters FROM #page WHERE REASONDESCRIPTION IS NOT NULL
        GROUP BY REASONDESCRIPTION ORDER BY Encounters DESC,MIN(SourceRow),REASONDESCRIPTION;
        SELECT TOP(10) REASONDESCRIPTION,AVG(TOTAL_CLAIM_COST) AS AvgClaimCost FROM #page WHERE REASONDESCRIPTION IS NOT NULL
        GROUP BY REASONDESCRIPTION ORDER BY AvgClaimCost DESC,REASONDESCRIPTION;
    END
    ELSE IF @Page='finance'
    BEGIN
        -- Finance includes any partial year within the date filter.
        WITH totals AS (
            SELECT PAYER_NAME,SUM(PAYER_COVERAGE) AS PayerCoverage,SUM(PATIENT_PAYS) AS PatientPays
            FROM #page WHERE PAYER_NAME IS NOT NULL GROUP BY PAYER_NAME
        )
        SELECT t.PAYER_NAME,v.Component,v.Amount FROM totals t
        CROSS APPLY (VALUES(1,'PAYER_COVERAGE',t.PayerCoverage),(2,'PATIENT_PAYS',t.PatientPays)) v(SortOrder,Component,Amount)
        ORDER BY v.SortOrder,t.PAYER_NAME;
        SELECT CONVERT(varchar(4),[YEAR]) AS YearLabel,SUM(TOTAL_CLAIM_COST) AS TotalClaimCost
        FROM #page GROUP BY [YEAR] ORDER BY [YEAR];
    END
    ELSE
    BEGIN
        -- Hour keys are strings in Dash. The monthly plot had a malformed x argument.
        SELECT CONVERT(varchar(2),[HOUR]) AS HourLabel,COUNT_BIG(*) AS Encounters FROM #page
        GROUP BY [HOUR] ORDER BY HourLabel;
        SELECT MONTH_NAME,COUNT_BIG(*) AS Encounters FROM #page GROUP BY MONTH_NAME
        ORDER BY Encounters DESC,MIN(SourceRow),MONTH_NAME;
    END;
END;
GO
-- Available global filters and dashboard default date bounds.
SELECT MIN(ENCOUNTER_DATE) AS DefaultStartDate,MAX(ENCOUNTER_DATE) AS DefaultEndDate FROM clean.encounters;
SELECT DISTINCT ENCOUNTERCLASS FROM clean.encounters WHERE ENCOUNTERCLASS IS NOT NULL ORDER BY ENCOUNTERCLASS;
SELECT DISTINCT PAYER_NAME FROM clean.encounters WHERE PAYER_NAME IS NOT NULL ORDER BY PAYER_NAME;
SELECT DISTINCT GENDER FROM clean.patients WHERE GENDER IS NOT NULL ORDER BY GENDER;
-- Each call is independently executable in HospitalPatientRecords.
EXEC report.Dashboard @Page='overview';
EXEC report.Dashboard @Page='patients';
EXEC report.Dashboard @Page='clinical';
EXEC report.Dashboard @Page='finance';
EXEC report.Dashboard @Page='trends';
EXEC report.Dashboard @Page='trends',@StartDate='20210101',@EndDate='20211231',
    @EncounterClass=N'Wellness',@Gender=N'Female',@Payer=N'Medicare',@Focus=N'January';
EXEC report.Dashboard @Page='overview',@StartDate='19000101',@EndDate='19000101';
GO
