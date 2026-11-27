-- Cell 09: Run distributions, correlations and statistical tests
-- Run in HospitalPatientRecords. No edits. Results contain chart data, computed test statistics and the original title claims.
-- A separate SSMS query tab is fine. Execute the entire cell, including any GO lines.

USE HospitalPatientRecords;
GO

-- Log of the upper chi-square tail, using regularized incomplete gamma Q(a,x).
-- Use a series for P at x < a+1 and a continued fraction for Q otherwise.
-- Integer chi-square degrees of freedom imply integer/half-integer a; log Gamma
-- follows from Gamma(1)=1, Gamma(1/2)=sqrt(pi), and the recurrence.
CREATE OR ALTER FUNCTION report.LogChiSquareP(@stat float,@df int)
RETURNS float
AS
BEGIN
    IF @stat IS NULL OR @stat<0 OR @df IS NULL OR @df<1 RETURN NULL;
    IF @stat=0 RETURN 0;
    DECLARE @a float=@df/2.0,@x float=@stat/2.0,@logGamma float,
        @step float,@prefactor float,@term float,@s float,@ap float,
        @b float,@c float,@d float,@h float,@an float,@delta float,@lower float,
        @i int=0,@small float=1.0E-280,@eps float=1.0E-14;
    SET @step=CASE WHEN @df%2=0 THEN 1.0 ELSE 0.5 END;
    SET @logGamma=CASE WHEN @df%2=0 THEN 0.0 ELSE LOG(PI())/2.0 END;
    WHILE @step<@a BEGIN SET @logGamma+=LOG(@step); SET @step+=1.0; END;
    SET @prefactor=-@x+@a*LOG(@x)-@logGamma;
    IF @x<@a+1.0
    BEGIN
        IF @prefactor < -700 RETURN 0.0;
        SET @ap=@a; SET @term=1.0/@a; SET @s=@term;
        WHILE @i<1000 AND ABS(@term)>ABS(@s)*@eps
        BEGIN
            SET @i+=1; SET @ap+=1.0; SET @term*=@x/@ap; SET @s+=@term;
        END;
        SET @lower=@s*EXP(@prefactor);
        RETURN CASE WHEN @lower<1.0 THEN LOG(1.0-@lower) END;
    END;
    SET @b=@x+1.0-@a; SET @c=1.0/@small; SET @d=1.0/@b; SET @h=@d;
    WHILE @i<1000
    BEGIN
        SET @i+=1; SET @an=-CONVERT(float,@i)*(@i-@a); SET @b+=2.0;
        SET @d=@an*@d+@b; IF ABS(@d)<@small SET @d=@small;
        SET @c=@b+@an/@c; IF ABS(@c)<@small SET @c=@small;
        SET @d=1.0/@d; SET @delta=@d*@c; SET @h*=@delta;
        IF ABS(@delta-1.0)<@eps BREAK;
    END;
    RETURN CASE WHEN @h>0 THEN @prefactor+LOG(@h) END;
END;
GO
-- Histograms use 50 equal-width bins per scale, empty bins included. Last bin is right-closed.
WITH nums AS (
    SELECT 0 AS n UNION ALL SELECT n+1 FROM nums WHERE n<49
), points AS (
    SELECT a.ScaleName,a.Amount FROM clean.encounters e
    CROSS APPLY (VALUES('Raw claim',CONVERT(float,e.TOTAL_CLAIM_COST)),('Log1p claim',e.COST_LOG)) a(ScaleName,Amount)
), limits AS (
    SELECT ScaleName,CASE WHEN MIN(Amount)=MAX(Amount) THEN MIN(Amount)-0.5 ELSE MIN(Amount) END AS Lo,
           CASE WHEN MIN(Amount)=MAX(Amount) THEN MAX(Amount)+0.5 ELSE MAX(Amount) END AS Hi
    FROM points GROUP BY ScaleName
), bins AS (
    SELECT p.ScaleName,CASE WHEN p.Amount=l.Hi THEN 49 ELSE
        CONVERT(int,FLOOR((p.Amount-l.Lo)/(l.Hi-l.Lo)*50.0)) END AS BinIndex,COUNT_BIG(*) AS Frequency
    FROM points p JOIN limits l ON l.ScaleName=p.ScaleName
    GROUP BY p.ScaleName,CASE WHEN p.Amount=l.Hi THEN 49 ELSE
        CONVERT(int,FLOOR((p.Amount-l.Lo)/(l.Hi-l.Lo)*50.0)) END
)
SELECT l.ScaleName,n.n+1 AS BinNumber,l.Lo+n.n*(l.Hi-l.Lo)/50.0 AS LowerEdge,
       l.Lo+(n.n+1)*(l.Hi-l.Lo)/50.0 AS UpperEdge,COALESCE(b.Frequency,0) AS Frequency
FROM limits l CROSS JOIN nums n LEFT JOIN bins b ON b.ScaleName=l.ScaleName AND b.BinIndex=n.n
ORDER BY l.ScaleName,n.n;

-- Spearman is Pearson correlation of average ranks. The six published features are non-null.
DROP TABLE IF EXISTS #Ranks, #Spearman, #Test;
SELECT e.Id,v.MetricOrder,v.Metric,
       CONVERT(float,RANK() OVER(PARTITION BY v.MetricOrder ORDER BY v.X))+
        (COUNT_BIG(*) OVER(PARTITION BY v.MetricOrder,v.X)-1)*0.5 AS Midrank
INTO #Ranks
FROM clean.encounters e CROSS APPLY (VALUES
 (1,'TOTAL_CLAIM_COST',CONVERT(float,e.TOTAL_CLAIM_COST)),(2,'PATIENT_PAYS',CONVERT(float,e.PATIENT_PAYS)),
 (3,'PAYER_COVERAGE',CONVERT(float,e.PAYER_COVERAGE)),(4,'PROCEDURE_COUNT',CONVERT(float,e.PROCEDURE_COUNT)),
 (5,'AGE_AT_ENCOUNTER',CONVERT(float,e.AGE_AT_ENCOUNTER)),(6,'DURATION_MIN',e.DURATION_MIN)) v(MetricOrder,Metric,X);
CREATE UNIQUE CLUSTERED INDEX IX_Ranks ON #Ranks(Id,MetricOrder);
SELECT a.MetricOrder AS RowOrder,b.MetricOrder AS ColumnOrder,a.Metric AS RowMetric,b.Metric AS ColumnMetric,
       COUNT_BIG(*) AS N,
       (SUM(a.Midrank*b.Midrank)-SUM(a.Midrank)*AVG(b.Midrank))/
       NULLIF(SQRT((SUM(a.Midrank*a.Midrank)-SUM(a.Midrank)*AVG(a.Midrank))*
                   (SUM(b.Midrank*b.Midrank)-SUM(b.Midrank)*AVG(b.Midrank))),0) AS SpearmanRho
INTO #Spearman
FROM #Ranks a JOIN #Ranks b ON b.Id=a.Id
GROUP BY a.MetricOrder,b.MetricOrder,a.Metric,b.Metric;
SELECT RowMetric,ColumnMetric,N,SpearmanRho FROM #Spearman ORDER BY RowOrder,ColumnOrder;

-- The notebook labels these axes log scale. The plotted values are already transformed by log1p.
-- Tukey box summaries. The notebook hides fliers; whiskers are observed values within the fences.
WITH points AS (
    SELECT 'Claim by class' AS Plot,e.ENCOUNTERCLASS AS Category,e.COST_LOG AS LogAmount FROM clean.encounters e
    WHERE e.ENCOUNTERCLASS IS NOT NULL
    UNION ALL
    SELECT 'Patient pays by insurance',CASE WHEN IS_INSURED=1 THEN N'Insured' ELSE N'Uninsured' END,
        LOG(1.0+CONVERT(float,PATIENT_PAYS)) FROM clean.encounters
), q AS (
    SELECT *,PERCENTILE_CONT(0.25) WITHIN GROUP(ORDER BY LogAmount) OVER(PARTITION BY Plot,Category) AS Q1,
             PERCENTILE_CONT(0.50) WITHIN GROUP(ORDER BY LogAmount) OVER(PARTITION BY Plot,Category) AS Median,
             PERCENTILE_CONT(0.75) WITHIN GROUP(ORDER BY LogAmount) OVER(PARTITION BY Plot,Category) AS Q3
    FROM points
)
SELECT Plot,Category,COUNT_BIG(*) AS N,MAX(Q1) AS Q1,MAX(Median) AS Median,MAX(Q3) AS Q3,
       MIN(CASE WHEN LogAmount>=Q1-1.5*(Q3-Q1) THEN LogAmount END) AS LowerWhisker,
       MAX(CASE WHEN LogAmount<=Q3+1.5*(Q3-Q1) THEN LogAmount END) AS UpperWhisker
FROM q GROUP BY Plot,Category ORDER BY Plot,Category;

-- Outlier count plot and Pearson chi-square. Drop empty margins and use no Yates correction.
DROP TABLE IF EXISTS #Contingency;
WITH obs AS (
    SELECT ENCOUNTERCLASS,COUNT_BIG(*) AS N,COUNT_BIG(CASE WHEN FLAG_COST_OUTLIER=1 THEN 1 END) AS Flagged
    FROM clean.encounters WHERE ENCOUNTERCLASS IS NOT NULL GROUP BY ENCOUNTERCLASS
), cells AS (
    SELECT o.ENCOUNTERCLASS,x.Flag,x.Observed,o.N FROM obs o
    CROSS APPLY(VALUES(0,o.N-o.Flagged),(1,o.Flagged)) x(Flag,Observed)
)
SELECT ENCOUNTERCLASS,Flag,Observed,
       CONVERT(float,N)*SUM(Observed) OVER(PARTITION BY Flag)/NULLIF(SUM(CASE WHEN Flag=0 THEN N ELSE 0 END) OVER(),0) AS ExpectedCount
INTO #Contingency FROM cells;
SELECT ENCOUNTERCLASS,Flag,Observed,ExpectedCount FROM #Contingency ORDER BY ENCOUNTERCLASS,Flag;
CREATE TABLE #Test (TestName varchar(60),Statistic float,DegreesOfFreedom int NULL,EffectSize float NULL,
                    NaturalLogP float NULL,Method nvarchar(250),NotebookTitleClaim nvarchar(180));
WITH chi AS (
    SELECT SUM(SQUARE(Observed-ExpectedCount)/NULLIF(ExpectedCount,0)) AS ChiSquare,
           SUM(Observed) AS N,COUNT(DISTINCT ENCOUNTERCLASS)-1 AS ClassDf,
           COUNT(DISTINCT CASE WHEN ExpectedCount>0 THEN Flag END)-1 AS FlagDf
    FROM #Contingency
)
INSERT #Test
SELECT 'Pearson chi-square',ChiSquare,ClassDf*FlagDf,
       SQRT(ChiSquare/NULLIF(CONVERT(float,N)*CASE WHEN ClassDf<FlagDf THEN ClassDf ELSE FlagDf END,0)),
       report.LogChiSquareP(ChiSquare,ClassDf*FlagDf),N'Pearson chi-square asymptotic tail. Effect size is Cramér''s V.',
       N'Cramér''s V = 0.2738 (title only)' FROM chi;

-- Kruskal-Wallis uses pooled average ranks and a tie-corrected H statistic.
WITH ranks AS (
    SELECT ENCOUNTERCLASS,CONVERT(float,RANK() OVER(ORDER BY TOTAL_CLAIM_COST))
        +(COUNT_BIG(*) OVER(PARTITION BY TOTAL_CLAIM_COST)-1)*0.5 AS Midrank
    FROM clean.encounters WHERE ENCOUNTERCLASS IS NOT NULL
), class_groups AS (
    SELECT ENCOUNTERCLASS,COUNT_BIG(*) AS n,SUM(Midrank) AS RankSum FROM ranks GROUP BY ENCOUNTERCLASS
), ties AS (
    SELECT CONVERT(float,COUNT_BIG(*)) AS t FROM ranks GROUP BY Midrank
), totals AS (
    SELECT SUM(CONVERT(float,n)) AS N,COUNT(*)-1 AS Df,SUM(SQUARE(RankSum)/n) AS Term FROM class_groups
), h AS (
    SELECT Df,(12.0*Term/NULLIF(N*(N+1.0),0)-3.0*(N+1.0))/
        NULLIF(1.0-(SELECT SUM(t*t*t-t) FROM ties)/NULLIF(N*N*N-N,0),0) AS H
    FROM totals
)
INSERT #Test
SELECT 'Kruskal-Wallis',H,Df,NULL,report.LogChiSquareP(H,Df),
       N'Pooled midranks, tie-corrected H, chi-square asymptotic tail.',N'p < 0.001 (title only)' FROM h;

-- Mann-Whitney reports U for uninsured, plus two-sided normal tail with tie and continuity correction.
WITH group_ranks AS (
    SELECT e.IS_INSURED,r.Midrank FROM clean.encounters e JOIN #Ranks r ON r.Id=e.Id AND r.MetricOrder=2
), ties AS (
    SELECT CONVERT(float,COUNT_BIG(*)) AS t FROM group_ranks GROUP BY Midrank
), sizes AS (
    SELECT CONVERT(float,COUNT_BIG(CASE WHEN IS_INSURED=0 THEN 1 END)) AS n0,
           CONVERT(float,COUNT_BIG(CASE WHEN IS_INSURED=1 THEN 1 END)) AS n1,
           SUM(CASE WHEN IS_INSURED=0 THEN Midrank ELSE 0 END) AS R0
    FROM group_ranks
), calc AS (
    SELECT n0,n1,R0-n0*(n0+1.0)/2.0 AS U0,
           SQRT(n0*n1/12.0*((n0+n1+1.0)-
               (SELECT SUM(t*t*t-t) FROM ties)/NULLIF((n0+n1)*(n0+n1-1.0),0))) AS Sigma
    FROM sizes
), standardized AS (
    SELECT n0,n1,U0,CASE WHEN ABS(U0-n0*n1/2.0)>0.5
        THEN (ABS(U0-n0*n1/2.0)-0.5)/NULLIF(Sigma,0) ELSE 0.0 END AS AbsZ FROM calc
)
INSERT #Test
SELECT 'Mann-Whitney U',U0,NULL,NULL,report.LogChiSquareP(SQUARE(AbsZ),1),
       N'Uninsured U, tie-adjusted normal approximation, two-sided, with continuity correction.',
       N'p < 0.001 (title only)' FROM standardized WHERE n0>0 AND n1>0;

-- Spearman coefficient is exact to floating-point precision. P uses an asymptotic Fisher-z approximation.
INSERT #Test
SELECT 'Spearman: procedures vs claim',SpearmanRho,NULL,NULL,
       CASE WHEN ABS(SpearmanRho)<1.0 AND N>3 THEN report.LogChiSquareP(
           SQUARE(SQRT(N-3.0)*0.5*LOG((1.0+SpearmanRho)/(1.0-SpearmanRho))),1) END,
       N'Pearson on pooled midranks. Approximate two-sided Fisher-z p-value for this large sample.',
       N'r_s = +0.673, p < 0.001 (title only)'
FROM #Spearman WHERE RowOrder=4 AND ColumnOrder=1;
-- Natural and base-10 log p remain readable when a positive p underflows float.
SELECT TestName,Statistic,DegreesOfFreedom,EffectSize,NaturalLogP,NaturalLogP/LOG(10.0) AS Log10P,
       CASE WHEN NaturalLogP>=-700 THEN EXP(NaturalLogP) END AS ApproxP,
       CASE WHEN NaturalLogP<LOG(0.001) THEN 'p < 0.001' WHEN NaturalLogP IS NOT NULL THEN 'p >= 0.001' END AS PDecision,
       Method,NotebookTitleClaim
FROM #Test ORDER BY TestName;

-- Numeric cross-checks use the independent notebook-input replay as the reference.
SELECT e.TestName AS [Check],e.Expected,
       CASE WHEN e.TestName='Cramer V' THEN a.EffectSize ELSE a.Statistic END AS Actual,
       CASE WHEN ABS(e.Expected-CASE WHEN e.TestName='Cramer V' THEN a.EffectSize ELSE a.Statistic END)<=e.Tolerance
           THEN 'PASS' ELSE 'FAIL' END AS [PASS/FAIL]
FROM (VALUES
    ('Kruskal-Wallis','Kruskal-Wallis',2025.1937917704458E0,1.0E-6),
    ('Pearson chi-square','Pearson chi-square',2095.9461748492827E0,1.0E-6),
    ('Cramer V','Pearson chi-square',0.27413091767386155E0,1.0E-8),
    ('Mann-Whitney U','Mann-Whitney U',129882537.0E0,0.0E0),
    ('Spearman: procedures vs claim','Spearman: procedures vs claim',0.6730063597308135E0,1.0E-8)
) e(TestName,ResultName,Expected,Tolerance) LEFT JOIN #Test a ON a.TestName=e.ResultName
ORDER BY e.TestName;

-- Scatter and OLS fit on procedure count versus log claim. Seaborn's unseeded bootstrap band is stochastic.
SELECT Id,PROCEDURE_COUNT,COST_LOG FROM clean.encounters ORDER BY SourceRow,Id;
WITH inputs AS (
    SELECT CONVERT(float,PROCEDURE_COUNT) AS X,COST_LOG AS Y FROM clean.encounters
), moments AS (
    SELECT COUNT_BIG(*) AS N,AVG(X) AS MeanX,AVG(Y) AS MeanY,MIN(X) AS MinX,MAX(X) AS MaxX,
        SUM(X*X)-SUM(X)*AVG(X) AS Sxx,SUM(X*Y)-SUM(X)*AVG(Y) AS Sxy FROM inputs
), fit AS (
    SELECT *,Sxy/NULLIF(Sxx,0) AS Slope,MeanY-Sxy/NULLIF(Sxx,0)*MeanX AS Intercept FROM moments
), grid AS (
    SELECT 0 AS i UNION ALL SELECT i+1 FROM grid WHERE i<99
)
SELECT f.N,f.Slope,f.Intercept,x.X AS ProcedureCountGrid,f.Intercept+f.Slope*x.X AS FittedLogCost
FROM fit f CROSS JOIN grid g CROSS APPLY (VALUES(f.MinX+(f.MaxX-f.MinX)*g.i/99.0)) x(X)
ORDER BY g.i;
DROP TABLE IF EXISTS #Ranks, #Spearman, #Test, #Contingency;
GO
