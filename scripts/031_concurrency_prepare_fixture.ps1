param(
  [Parameter(Mandatory)][ValidateSet(1,2,3,4)][int] $Case,
  [Parameter(Mandatory)][string] $OutputDirectory
)

# Emits SQL files only. This tool does not open a PostgreSQL connection.
$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot '025_stale_concurrency_fixture_provisioning.sql'
$expected = 'C7F47C95F1E2C949F0B4CB849D7759E2C2390275163FCB503EFD77C0CABA16D6'
if ((Get-FileHash -Algorithm SHA256 -LiteralPath $source).Hash -ne $expected) {
  # Also accept a checkout with different line endings only after checking its normalized bytes.
  $normalized = [IO.File]::ReadAllText($source).Replace([string][char]13, '')
  $normalizedHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
    [Text.Encoding]::UTF8.GetBytes($normalized)))
  if ($normalizedHash -ne 'C7F47C95F1E2C949F0B4CB849D7759E2C2390275163FCB503EFD77C0CABA16D6') { throw 'Historical provisioning source drifted.' }
}

$text = [IO.File]::ReadAllText($source).Replace([string][char]13, '')
$text = $text.Substring($text.IndexOf('-- SP00 (READ ONLY)'))
$starts = [regex]::Matches($text, '(?m)^-- SP00 \(READ ONLY\)|^begin;$')
if ($starts.Count -ne 12) { throw 'Unexpected historical checkpoint layout.' }

$parts = for ($i=0; $i -lt $starts.Count; $i++) {
  $end = if ($i+1 -lt $starts.Count) { $starts[$i+1].Index } else { $text.Length }
  $text.Substring($starts[$i].Index, $end-$starts[$i].Index)
}

foreach ($index in 7,11) {
  $version = if ($index -eq 7) { '01' } else { '02' }
  $insert = @'
insert into s2t_fhir.governance_item(
  governance_item_id,baseline_version_id,item_code,classification_value_id,title,created_by_principal_id)
select '0255VV10-0000-4000-8000-000000000001','0255VV01-0000-4000-8000-000000000001',
       'T031-CONC-APPROVAL',v.reference_value_id,'Fixture release approval','0255a000-0000-4000-8000-000000000001'
from s2t_fhir.reference_value v join s2t_fhir.reference_domain d using(reference_domain_id)
where d.domain_code='GOVERNANCE_CLASSIFICATION' and v.value_code='GOVERNANCE_DECISION';

insert into s2t_fhir.governance_action(
  governance_action_id,governance_item_id,action_type_value_id,occurred_at,actor_principal_id,
  initiating_human_principal_id,rationale)
select '0255VV11-0000-4000-8000-000000000001','0255VV10-0000-4000-8000-000000000001',
       v.reference_value_id,transaction_timestamp(),'0255a000-0000-4000-8000-000000000001',
       '0255a000-0000-4000-8000-000000000001','Synthetic release approval'
from s2t_fhir.reference_value v join s2t_fhir.reference_domain d using(reference_domain_id)
where d.domain_code='GOVERNANCE_ACTION_TYPE' and v.value_code='APPROVED';

'@
  $needle = 'insert into s2t_fhir.release_gate_result(release_gate_evaluation_id,release_gate_requirement_id,requirement_outcome_value_id,evidence_json,explanation)'
  if ([regex]::Matches($parts[$index],[regex]::Escape($needle)).Count -ne 1) { throw 'Gate result anchor drifted.' }
  $parts[$index] = $parts[$index].Replace($needle, ($insert.Replace('VV',$version) +
    $needle.Replace('evidence_json','governance_action_id,evidence_json')))
  $link = "req.release_gate_requirement_id,o.reference_value_id,case when req.requirement_code='GOVERNANCE_APPROVED' then '0255${version}11-0000-4000-8000-000000000001'::uuid end,jsonb_build_object"
  $anchor = 'req.release_gate_requirement_id,o.reference_value_id,jsonb_build_object'
  if ([regex]::Matches($parts[$index],[regex]::Escape($anchor)).Count -ne 1) { throw 'Approval link anchor drifted.' }
  $parts[$index] = $parts[$index].Replace($anchor,$link)
}

# One fresh backend per finalization. Stage 05 has only publish/review/approval work.
$stages = @(
  ($parts[0]+$parts[1]), $parts[2], $parts[3], $parts[4],
  ($parts[5..11] -join '')
)
$out = (Resolve-Path -LiteralPath $OutputDirectory).Path
$destinations = for ($i=1; $i -le 5; $i++) {
  Join-Path $out ('031-conc-{0}-stage-{1:00}.sql' -f $Case,$i)
}
foreach ($p in $destinations) {
  if (Test-Path -LiteralPath $p) { throw "Refusing to overwrite $p" }
}
for ($i=0; $i -lt $stages.Count; $i++) {
  $sql = $stages[$i].Replace('0255',"031$Case").
    Replace('T025-STALE-20261016-R1',"T031-CONC-$Case").
    Replace('t025-stale-20261016-r1',"t031-conc-$Case").
    Replace('T025-STALE',"T031-CONC-$Case").Replace('T025 stale',"T031 concurrency $Case")
  $sql = [regex]::Replace($sql, '(?m)^begin;$', 'begin isolation level read committed;')
  $header = "-- TEST-only fixture T031-CONC-$Case, stage $($i+1). Requires explicit provisioning approval."
  [IO.File]::WriteAllText($destinations[$i], "$header$([Environment]::NewLine)$sql", [Text.UTF8Encoding]::new($false))
  Write-Output $destinations[$i]
}
