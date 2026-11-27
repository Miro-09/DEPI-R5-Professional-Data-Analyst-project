-- Cell 12: Export cleaned data and audit reports
-- Run in HospitalPatientRecords. Results list the export objects and check that publication passed. Follow the comments for CSV files with headers.
-- A separate SSMS query tab is fine. Execute the entire cell, including any GO lines.

USE HospitalPatientRecords;
GO

-- Each row is one CSV and its complete SELECT. By default audit exports describe the current publication.
CREATE OR ALTER VIEW report.ExportManifest AS
SELECT FileName,QueryText FROM (VALUES
    ('patients_clean.csv',N'SELECT * FROM clean.patients ORDER BY Id;'),
    ('encounters_clean.csv',N'SELECT * FROM clean.encounters ORDER BY SourceRow,Id;'),
    ('procedures_clean.csv',N'SELECT * FROM clean.procedures ORDER BY ProcedureId;'),
    ('payers_clean.csv',N'SELECT * FROM clean.payers ORDER BY Id;'),
    ('organizations_clean.csv',N'SELECT * FROM clean.organizations ORDER BY Id;'),
    ('raw_summary.csv',N'SELECT Dataset,Rows_Before,Columns_Before,Missing_Before,Raw_Exact_Duplicates FROM audit.DataSummary WHERE RunId=(SELECT RunId FROM audit.LatestPublication) ORDER BY Dataset;'),
    ('clean_summary.csv',N'SELECT * FROM audit.DataSummary WHERE RunId=(SELECT RunId FROM audit.LatestPublication) ORDER BY Dataset;'),
    ('conversion_report.csv',N'SELECT Dataset,CheckName AS ColumnName,IssueCount AS ConversionErrors FROM audit.CheckResult WHERE RunId=(SELECT RunId FROM audit.LatestPublication) AND Phase=''Conversion'' ORDER BY Dataset,CheckName;'),
    ('category_report.csv',N'SELECT * FROM audit.CheckResult WHERE RunId=(SELECT RunId FROM audit.LatestPublication) AND Phase=''Category'' ORDER BY Dataset,CheckName;'),
    ('missing_values.csv',N'SELECT Phase,Dataset,ColumnName,MissingCount,CONVERT(decimal(7,2),100.0*MissingCount/NULLIF([[RowCount]],0)) AS MissingPercent FROM audit.MissingValue WHERE RunId=(SELECT RunId FROM audit.LatestPublication) ORDER BY Phase,Dataset,ColumnName;'),
    ('duplicate_audit.csv',N'SELECT Dataset,[Exact Duplicates],[Missing Primary Keys],[Rows With Duplicate Keys] FROM (SELECT Dataset,CheckName,IssueCount FROM audit.CheckResult WHERE RunId=(SELECT RunId FROM audit.LatestPublication) AND Phase=''Duplicate'') d PIVOT (MAX(IssueCount) FOR CheckName IN ([Exact Duplicates],[Missing Primary Keys],[Rows With Duplicate Keys])) p ORDER BY Dataset;'),
    ('integrity_report.csv',N'SELECT CheckName,IssueCount AS InvalidRecords FROM audit.CheckResult WHERE RunId=(SELECT RunId FROM audit.LatestPublication) AND Phase=''Integrity'' ORDER BY CheckName;'),
    ('validation_report.csv',N'SELECT Dataset,CheckName,Severity,IssueCount AS InvalidRecords FROM audit.CheckResult WHERE RunId=(SELECT RunId FROM audit.LatestPublication) AND Phase=''Validation'' ORDER BY Dataset,CheckName;'),
    ('logical_validation_report.csv',N'SELECT * FROM audit.LogicalValidationReport ORDER BY FlagName;'),
    ('outlier_summary.csv',N'SELECT Dataset,CheckName,IssueCount FROM audit.CheckResult WHERE RunId=(SELECT RunId FROM audit.LatestPublication) AND Phase=''Quality'' AND CheckName IN (''Encounter Cost Outliers'',''Procedure Cost Outliers'',''Extreme Encounter Durations'') ORDER BY Dataset,CheckName;'),
    ('final_validation_report.csv',N'SELECT Dataset,CheckName,CONVERT(bit,CASE WHEN IssueCount=0 THEN 1 ELSE 0 END) AS Passed,IssueCount FROM audit.CheckResult WHERE RunId=(SELECT RunId FROM audit.LatestPublication) AND Phase=''Final'' ORDER BY Dataset,CheckName;'),
    ('quality_status_report.csv',N'SELECT c.Dataset,c.CheckName,c.Severity,c.IssueCount,p.[Status] FROM audit.CheckResult c JOIN audit.LatestPublication p ON p.RunId=c.RunId WHERE c.Phase=''Quality'' ORDER BY c.Severity,c.CheckName;'),
    ('after_death_summary.csv',N'SELECT * FROM audit.AfterDeathSummary;'),
    ('procedure_timing_report.csv',N'SELECT * FROM audit.ProcedureTimingReport;'),
    ('encounters_after_death_review.csv',N'SELECT e.*,f.PATIENT_DEATHDATE,f.DAYS_AFTER_DEATH FROM clean.encounters e JOIN audit.EncounterFlags f ON f.Id=e.Id WHERE e.FLAG_AFTER_DEATH=1 ORDER BY e.SourceRow,e.Id;'),
    ('procedures_timing_review.csv',N'SELECT * FROM clean.procedures WHERE FLAG_OUTSIDE_ENCOUNTER=1 ORDER BY ProcedureId;'),
    ('encounter_flags.csv',N'SELECT * FROM audit.EncounterFlags ORDER BY SourceRow,Id;'),
    ('procedure_flags.csv',N'SELECT * FROM audit.ProcedureFlags ORDER BY ProcedureId;'),
    ('latest_input_issues.csv',N'SELECT Phase,Dataset,CheckName,RecordKey,Detail FROM audit.FlaggedInput WHERE RunId=(SELECT RunId FROM audit.LatestAttempt) ORDER BY FindingId;')
) e(FileName,QueryText);
GO
IF NOT EXISTS(SELECT 1 FROM audit.LatestPublication)
    THROW 50021,'CSV export requires a successful clean publication.',1;
SELECT * FROM audit.LatestPublication;
SELECT FileName,QueryText FROM report.ExportManifest ORDER BY FileName;
GO
/*
-- Export one file in SSMS 21
In Tools > Options > Query Results > SQL Server > Results to Grid, enable
Include column headers when copying or saving the results. Open a new query
tab, set its database to HospitalPatientRecords, and run the QueryText for the
desired file in Results to Grid mode. Right-click the grid, choose Save Results
As, select CSV, and use the filename from the manifest. Keep ZIP and code
columns typed as text if later opening the CSV in a spreadsheet.

-- Export all files with RFC-style CSV escaping
Run the following in Windows PowerShell 5.1 with the same Windows login.
Edit the two settings at the top. The output path is local to PowerShell.
This emits headers for empty results, quotes fields, doubles embedded quotes,
and writes UTF-8 with a BOM. Review files can contain patient-level details.

$instance = '.'
$folder = 'C:\HospitalPatientRecords\exports'
$ErrorActionPreference = 'Stop'
$connection = New-Object System.Data.SqlClient.SqlConnection
$builder = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
$builder.DataSource = $instance
$builder.InitialCatalog = 'HospitalPatientRecords'
$builder.IntegratedSecurity = $true
$connection.ConnectionString = $builder.ConnectionString
$invariant = [Globalization.CultureInfo]::InvariantCulture
$utf8 = [System.Text.UTF8Encoding]::new($true)
function ConvertTo-CsvField($item) {
    if ($null -eq $item -or $item -is [DBNull]) { return '""' }
    if ($item -is [DateTime]) { $item = $item.ToString('yyyy-MM-ddTHH:mm:ss.fffffff',$invariant) }
    elseif ($item -is [IFormattable]) { $item = $item.ToString($null,$invariant) }
    return '"' + ([string]$item).Replace('"','""') + '"'
}
[void][IO.Directory]::CreateDirectory($folder)
$connection.Open()
$transaction = $null
try {
    $transaction = $connection.BeginTransaction()
    $cmd = $connection.CreateCommand()
    $cmd.Transaction = $transaction
    $cmd.CommandTimeout = 120
    $cmd.CommandText = "DECLARE @r int; EXEC @r=sys.sp_getapplock @Resource=N'HospitalPatientRecords.Publish', @LockMode=N'Shared', @LockOwner=N'Transaction', @LockTimeout=60000; SELECT @r;"
    if ([int]($cmd.ExecuteScalar()) -lt 0) { throw 'Could not acquire the project export lock.' }
    $cmd.CommandText = 'SELECT COUNT(*) FROM audit.LatestPublication;'
    if ([int]($cmd.ExecuteScalar()) -ne 1) { throw 'Publish clean data before exporting.' }
    $cmd.CommandText = 'SELECT FileName,QueryText FROM report.ExportManifest ORDER BY FileName;'
    $catalog = $cmd.ExecuteReader()
    $files = @()
    try { while ($catalog.Read()) { $files += ,@($catalog.GetString(0),$catalog.GetString(1)) } }
    finally { $catalog.Dispose() }
    foreach ($entry in $files) {
        $cmd.CommandText = $entry[1]
        $reader = $cmd.ExecuteReader()
        $writer = $null
        try {
            $writer = [IO.StreamWriter]::new((Join-Path $folder $entry[0]),$false,$utf8)
            $line = for ($i=0; $i -lt $reader.FieldCount; $i++) { ConvertTo-CsvField ($reader.GetName($i)) }
            $writer.WriteLine(($line -join ','))
            while ($reader.Read()) {
                $line = for ($i=0; $i -lt $reader.FieldCount; $i++) { ConvertTo-CsvField ($reader.GetValue($i)) }
                $writer.WriteLine(($line -join ','))
            }
        }
        finally {
            if ($null -ne $writer) { $writer.Dispose() }
            $reader.Dispose()
        }
    }
    $transaction.Commit()
}
finally {
    if ($null -ne $transaction) { $transaction.Dispose() }
    $connection.Dispose()
}
*/