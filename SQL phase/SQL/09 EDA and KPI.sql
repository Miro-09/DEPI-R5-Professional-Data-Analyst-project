-- Cell 10: Run the remaining EDA and KPI queries
-- Run in HospitalPatientRecords. No edits. Results show trends, top reasons, payer totals, age groups and the nine KPIs.
-- A separate SSMS query tab is fine. Execute the entire cell, including any GO lines.

USE HospitalPatientRecords;
GO

-- Reusable KPIs. Keep the weighted coverage ratio separate from the mean of row rates.
CREATE OR ALTER VIEW report.ProjectKpis AS
WITH ranked AS (
    SELECT TOTAL_CLAIM_COST, ROW_NUMBER() OVER(ORDER BY TOTAL_CLAIM_COST,Id) AS rn,
           COUNT_BIG(*) OVER() AS n FROM clean.encounters
), med AS (
    SELECT CONVERT(decimal(21,3),AVG(CONVERT(decimal(21,3),TOTAL_CLAIM_COST))) AS MedianClaimCost
    FROM ranked WHERE rn IN((n+1)/2,(n+2)/2)
), totals AS (
    SELECT COUNT_BIG(*) AS TotalEncounters,COUNT(DISTINCT PATIENT) AS UniquePatients,
           SUM(TOTAL_CLAIM_COST) AS TotalClaimCost,SUM(PATIENT_PAYS) AS TotalPatientPays,
           SUM(PAYER_COVERAGE) AS TotalPayerCoverage,AVG(TOTAL_CLAIM_COST) AS MeanClaimCost,
           AVG(COVERAGE_RATE) AS MeanEncounterCoverageRate,
           COUNT_BIG(CASE WHEN FLAG_COST_OUTLIER=1 THEN 1 END) AS CostOutliers
    FROM clean.encounters
)
SELECT TotalEncounters,UniquePatients,TotalClaimCost,TotalPatientPays,TotalPayerCoverage,
       CONVERT(decimal(22,16),CONVERT(decimal(32,15),TotalPayerCoverage)/NULLIF(CONVERT(decimal(19,2),TotalClaimCost),0)) AS OverallCoverageRate,
       MeanClaimCost,med.MedianClaimCost,
       CONVERT(decimal(19,12),1.0*CostOutliers/NULLIF(TotalEncounters,0)) AS CostOutlierRate,
       MeanEncounterCoverageRate
FROM totals CROSS JOIN med;
GO
-- Executable rule is YEAR < 2022. The title gives the actual full-year range 2011-2021.
SELECT [YEAR],COUNT_BIG(*) AS Encounters,SUM(TOTAL_CLAIM_COST) AS TotalClaimCost,
       SUM(TOTAL_CLAIM_COST)/1000000.0 AS TotalClaimCostMillions
FROM clean.encounters WHERE [YEAR]<2022 GROUP BY [YEAR] ORDER BY [YEAR];

-- The EDA title says top by average cost. Code selects top ten by volume and plots their mean cost.
WITH reasons AS (
    SELECT REASONDESCRIPTION,TOTAL_CLAIM_COST,PROCEDURE_COUNT,
           PERCENTILE_CONT(0.5) WITHIN GROUP(ORDER BY TOTAL_CLAIM_COST) OVER(PARTITION BY REASONDESCRIPTION) AS MedianCost
    FROM clean.encounters WHERE REASONDESCRIPTION IS NOT NULL
)
SELECT TOP (10) REASONDESCRIPTION,COUNT_BIG(*) AS Encounters,AVG(TOTAL_CLAIM_COST) AS MeanCost,
       CONVERT(decimal(21,3),MAX(MedianCost)) AS MedianCost,AVG(CONVERT(decimal(19,6),PROCEDURE_COUNT)) AS MeanProcedures
FROM reasons GROUP BY REASONDESCRIPTION ORDER BY Encounters DESC,REASONDESCRIPTION;

-- Payer analysis includes No Insurance. AVG skips zero-claim null row rates.
SELECT PAYER_NAME,COUNT_BIG(*) AS TotalEncounters,SUM(TOTAL_CLAIM_COST) AS TotalClaimCost,
       SUM(PAYER_COVERAGE) AS PayerCoverage,SUM(PATIENT_PAYS) AS PatientPays,
       AVG(COVERAGE_RATE) AS MeanEncounterCoverageRate,
       CONVERT(decimal(32,15),SUM(PAYER_COVERAGE))/NULLIF(CONVERT(decimal(19,2),SUM(TOTAL_CLAIM_COST)),0) AS OverallCoverageRate
FROM clean.encounters WHERE PAYER_NAME IS NOT NULL GROUP BY PAYER_NAME ORDER BY TotalClaimCost DESC,PAYER_NAME;

-- EDA uses right-closed intervals, including (0,18] and (80,120]. Age 0 is excluded despite the label.
WITH age_bins AS (
    SELECT * FROM (VALUES (1,0,18,'Child (0-18)'),(2,18,35,'Young Adult (19-35)'),
        (3,35,50,'Adult (36-50)'),(4,50,65,'Middle-Aged (51-65)'),
        (5,65,80,'Senior (66-80)'),(6,80,120,'Elderly (80+)')) d(BinOrder,LowAge,HighAge,AgeGroup)
), binned AS (
    SELECT b.BinOrder,b.AgeGroup,e.Id,e.TOTAL_CLAIM_COST,
           PERCENTILE_CONT(0.5) WITHIN GROUP(ORDER BY e.TOTAL_CLAIM_COST) OVER(PARTITION BY b.BinOrder) AS MedianCost
    FROM age_bins b LEFT JOIN clean.encounters e ON e.AGE_AT_ENCOUNTER>b.LowAge AND e.AGE_AT_ENCOUNTER<=b.HighAge
)
SELECT AgeGroup,COUNT_BIG(Id) AS TotalEncounters,AVG(TOTAL_CLAIM_COST) AS MeanCost,
       CONVERT(decimal(21,3),MAX(MedianCost)) AS MedianCost,COALESCE(SUM(TOTAL_CLAIM_COST),0) AS TotalCost
FROM binned GROUP BY BinOrder,AgeGroup ORDER BY BinOrder;

-- The nine notebook KPIs plus an explicitly separate mean encounter coverage column.
SELECT TotalEncounters,UniquePatients,TotalClaimCost,TotalPatientPays,TotalPayerCoverage,
       CONVERT(decimal(7,2),100.0*OverallCoverageRate) AS OverallCoveragePercent,
       CONVERT(decimal(19,2),MeanClaimCost) AS MeanClaimCost,CONVERT(decimal(19,2),MedianClaimCost) AS MedianClaimCost,
       CONVERT(decimal(7,2),100.0*CostOutlierRate) AS CostOutlierPercent,
       CONVERT(decimal(7,2),100.0*MeanEncounterCoverageRate) AS MeanEncounterCoveragePercent
FROM report.ProjectKpis;
GO