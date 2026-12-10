-- Validation-time byte proof and atomic governed Candidate approval.
begin;
set local role s2t_fhir_owner;

-- Keep the 029 completion state machine, materialization checks, and replay
-- policy. This signature adds independently observed bytes and event evidence.
create or replace function s2t_fhir_api._service_complete_candidate_import_validation(
  p_request_id uuid,
  p_validation_attempt_id uuid,
  p_sheet_manifest jsonb,
  p_findings jsonb,
  p_summary jsonb,
  p_execution_fingerprint bytea,
  p_observed_sha256_digest bytea,
  p_observed_byte_size bigint,
  p_service_actor_id uuid,
  p_correlation_id uuid
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $function$
declare
  v_request s2t_fhir.candidate_import_request%rowtype;
  v_artifact_digest bytea;
  v_receipt jsonb;
  v_ruleset_id uuid;
  v_validation_id uuid;
  v_outcome_id uuid;
  v_outcome text;
  v_candidate_count bigint;
  v_accepted_count bigint;
  v_warning_count bigint;
  v_error_count bigint;
  v_quarantined_count bigint;
  v_actual_candidates bigint;
  v_actual_accepted bigint;
  v_actual_quarantined bigint;
  v_actual_mappings bigint;
  v_batch_count bigint;
  v_distinct_batch_count bigint;
  v_batch_min integer;
  v_batch_max integer;
  v_batch_rows bigint;
  v_manifest_reused boolean;
  v_finding jsonb;
  v_rule_id uuid;
  v_severity_id uuid;
  v_finding_id uuid;
  v_subject_role_id uuid;
  v_candidate_id uuid;
  v_metric record;
  v_metric_id uuid;
  v_quarantine_event_type_id uuid;
  v_quarantine_case_id uuid;
  v_opening_finding_id uuid;
  v_failed_import_status_id uuid;
  v_quarantined record;
  v_clean boolean;
  v_failure_code text;
  v_failure_message text;
begin
  if pg_catalog.jsonb_typeof(p_sheet_manifest) <> 'array'
     or pg_catalog.jsonb_typeof(p_findings) <> 'array'
     or pg_catalog.jsonb_typeof(p_summary) <> 'object'
     or pg_catalog.octet_length(p_execution_fingerprint) is distinct from 32 then
    raise exception 'FILE_SCHEMA_INVALID: validation completion envelope is invalid'
      using errcode = '22023';
  end if;
  select * into v_request from s2t_fhir.candidate_import_request r
  where r.candidate_import_request_id = p_request_id for update;
  if not found then
    raise exception 'IMPORT_CONFLICT: Candidate import request does not exist'
      using errcode = 'P0002';
  end if;
  if v_request.current_state <> 'VALIDATING' then
    if v_request.current_state in (
      'READY_TO_PUBLISH','PUBLISHED','VALIDATION_FAILED','FAILED','ABORTED'
    ) then
      raise exception 'COMPLETION_ALREADY_APPLIED: terminal completion replay is fail-closed'
        using errcode = '23514';
    end if;
    raise exception 'IMPORT_CONFLICT: validation completion requires VALIDATING'
      using errcode = '23505';
  end if;
  if v_request.validation_attempt_id is distinct from p_validation_attempt_id
     or v_request.validation_lease_expires_at < pg_catalog.transaction_timestamp() then
    raise exception 'IMPORT_CONFLICT: validation completion attempt is stale or expired'
      using errcode = '23505';
  end if;
  select a.sha256_digest into v_artifact_digest
  from s2t_fhir.artifact a
  join s2t_fhir.import_run i on i.artifact_id=a.artifact_id
  where a.artifact_id=v_request.artifact_id
    and i.import_run_id=v_request.import_run_id
    and i.baseline_version_id=v_request.baseline_version_id
    and a.byte_size=p_observed_byte_size
    and a.byte_size=v_request.declared_byte_size;
  if not found or pg_catalog.octet_length(p_observed_sha256_digest) is distinct from 32
     or v_artifact_digest is distinct from p_observed_sha256_digest then
    raise exception 'ARTIFACT_PROVENANCE_MISMATCH: validator bytes differ from registered artifact'
      using errcode='23514';
  end if;

  v_candidate_count := (p_summary ->> 'candidateCount')::bigint;
  v_accepted_count := (p_summary ->> 'acceptedCount')::bigint;
  v_warning_count := (p_summary ->> 'warningCount')::bigint;
  v_error_count := (p_summary ->> 'errorCount')::bigint;
  v_quarantined_count := (p_summary ->> 'quarantinedCount')::bigint;
  if pg_catalog.num_nulls(
       v_candidate_count, v_accepted_count, v_warning_count,
       v_error_count, v_quarantined_count) > 0
     or least(v_candidate_count, v_accepted_count, v_warning_count,
              v_error_count, v_quarantined_count) < 0 then
    raise exception 'FILE_SCHEMA_INVALID: validation counts are absent or negative'
      using errcode = '23514';
  end if;

  perform s2t_fhir._assert_candidate_import_materialization_totals(p_request_id);
  select count(*), count(distinct b.batch_number), min(b.batch_number),
         max(b.batch_number), coalesce(sum(b.row_count), 0)
    into v_batch_count, v_distinct_batch_count, v_batch_min,
         v_batch_max, v_batch_rows
  from s2t_fhir.candidate_import_staging_batch b
  where b.candidate_import_request_id = p_request_id
    and b.validation_attempt_id = p_validation_attempt_id;
  if v_batch_count = 0
     or v_batch_count <> v_distinct_batch_count
     or v_batch_min <> 0
     or v_batch_max <> v_batch_count - 1
     or v_batch_rows <> v_candidate_count
     or exists (
       select 1
       from s2t_fhir.candidate_import_staging_batch replay
       left join s2t_fhir.candidate_import_staging_batch root
         on root.candidate_import_staging_batch_id = replay.reused_from_staging_batch_id
       where replay.candidate_import_request_id = p_request_id
         and replay.validation_attempt_id = p_validation_attempt_id
         and replay.reused_from_staging_batch_id is not null
         and (root.candidate_import_staging_batch_id is null
           or root.reused_from_staging_batch_id is not null
           or root.candidate_import_request_id <> replay.candidate_import_request_id
           or root.batch_number <> replay.batch_number
           or root.batch_digest <> replay.batch_digest
           or root.row_count <> replay.row_count
           or root.encoded_byte_size <> replay.encoded_byte_size)
     ) then
    raise exception 'STAGING_REPLAY_MISMATCH: current validation attempt batch evidence is incomplete or inconsistent'
      using errcode = '23514';
  end if;

  select count(*),
         count(*) filter (where disposition.value_code = 'ACCEPTED'),
         count(*) filter (where disposition.value_code = 'QUARANTINED')
    into v_actual_candidates, v_actual_accepted, v_actual_quarantined
  from s2t_fhir.import_candidate_row row
  join s2t_fhir.reference_value disposition
    on disposition.reference_value_id = row.candidate_disposition_value_id
  where row.import_run_id = v_request.import_run_id;
  select count(*) into v_actual_mappings
  from s2t_fhir.mapping_record m
  where m.baseline_version_id = v_request.baseline_version_id;
  if v_candidate_count <> v_actual_candidates
     or v_accepted_count <> v_actual_accepted
     or v_quarantined_count <> v_actual_quarantined
     or v_actual_mappings <> v_actual_accepted
     or v_warning_count <> (select count(*) from pg_catalog.jsonb_array_elements(p_findings) f
                            where f ->> 'severity' in ('WARNING','ACCEPTED_EXCEPTION'))
     or v_error_count <> (select count(*) from pg_catalog.jsonb_array_elements(p_findings) f
                          where f ->> 'severity' = 'ERROR') then
    raise exception 'FILE_SCHEMA_INVALID: deterministic validation counts do not reconcile'
      using errcode = '23514';
  end if;

  v_manifest_reused := s2t_fhir._reconcile_candidate_import_artifact_manifest(
    v_request.artifact_id, p_sheet_manifest
  );

  select rs.validation_ruleset_id into strict v_ruleset_id
  from s2t_fhir.validation_ruleset rs
  where rs.ruleset_code = 'CATO-MEDICATIONREQUEST-XLSX'
    and rs.version_label = 'v1';
  v_clean := v_error_count = 0 and v_quarantined_count = 0
             and v_accepted_count > 0 and v_candidate_count = v_accepted_count;
  v_outcome := case when not v_clean then 'FAIL'
                    when v_warning_count > 0 then 'PASS_WITH_WARNINGS'
                    else 'PASS' end;
  select rv.reference_value_id into strict v_outcome_id
  from s2t_fhir.reference_value rv join s2t_fhir.reference_domain rd using(reference_domain_id)
  where rd.domain_code = 'VALIDATION_OUTCOME' and rv.value_code = v_outcome;
  insert into s2t_fhir.validation_run (
    import_run_id, validation_ruleset_id, artifact_id, artifact_digest,
    execution_fingerprint, started_at, completed_at,
    candidate_count, accepted_count, warning_count, error_count,
    quarantined_count, outcome_value_id, actor_principal_id,
    initiating_human_principal_id, summary_json
  ) values (
    v_request.import_run_id, v_ruleset_id, v_request.artifact_id,
    v_artifact_digest, p_execution_fingerprint,
    (select ir.started_at from s2t_fhir.import_run ir
     where ir.import_run_id = v_request.import_run_id),
    pg_catalog.transaction_timestamp(), v_candidate_count, v_accepted_count,
    v_warning_count, v_error_count, v_quarantined_count, v_outcome_id,
    p_service_actor_id, v_request.uploader_principal_id, p_summary
  ) returning validation_run_id into v_validation_id;

  select rv.reference_value_id into strict v_subject_role_id
  from s2t_fhir.reference_value rv join s2t_fhir.reference_domain rd using(reference_domain_id)
  where rd.domain_code = 'FINDING_ROW_ROLE' and rv.value_code = 'SUBJECT';
  for v_finding in select value from pg_catalog.jsonb_array_elements(p_findings)
  loop
    select rule.validation_rule_id into strict v_rule_id
    from s2t_fhir.validation_rule rule
    where rule.validation_ruleset_id = v_ruleset_id
      and rule.rule_code = v_finding ->> 'code' and rule.rule_version = '1';
    select rv.reference_value_id into strict v_severity_id
    from s2t_fhir.reference_value rv join s2t_fhir.reference_domain rd using(reference_domain_id)
    where rd.domain_code = 'SEVERITY' and rv.value_code = v_finding ->> 'severity';
    insert into s2t_fhir.validation_finding (
      validation_run_id, validation_rule_id, severity_value_id,
      finding_code, message, finding_fingerprint, collision_group_key,
      evidence_schema_id, evidence_schema_version, evidence_json
    ) values (
      v_validation_id, v_rule_id, v_severity_id,
      v_finding ->> 'code', v_finding ->> 'safeMessage',
      pg_catalog.decode(v_finding ->> 'fingerprint', 'hex'),
      v_finding ->> 'collisionGroup', 'candidate-import-finding', 'v1',
      coalesce(v_finding -> 'evidence', '{}'::jsonb)
    ) returning validation_finding_id into v_finding_id;
    if v_finding ? 'sourceSheetName' then
      select row.import_candidate_row_id into v_candidate_id
      from s2t_fhir.import_candidate_row row
      where row.import_run_id = v_request.import_run_id
        and row.source_sheet_name = v_finding ->> 'sourceSheetName'
        and row.source_row_number = (v_finding ->> 'sourceRowNumber')::integer
        and row.source_cell_range = v_finding ->> 'sourceCellRange';
      if found then
        insert into s2t_fhir.validation_finding_row (
          validation_finding_id, import_candidate_row_id, finding_row_role_value_id
        ) values (v_finding_id, v_candidate_id, v_subject_role_id);
      end if;
    end if;
  end loop;

  select rv.reference_value_id into strict v_quarantine_event_type_id
  from s2t_fhir.reference_value rv join s2t_fhir.reference_domain rd using(reference_domain_id)
  where rd.domain_code = 'QUARANTINE_EVENT_TYPE' and rv.value_code = 'OPENED';
  for v_quarantined in
    select row.import_candidate_row_id
    from s2t_fhir.import_candidate_row row
    join s2t_fhir.reference_value disposition
      on disposition.reference_value_id = row.candidate_disposition_value_id
    where row.import_run_id = v_request.import_run_id
      and disposition.value_code = 'QUARANTINED'
  loop
    select finding.validation_finding_id into v_opening_finding_id
    from s2t_fhir.validation_finding finding
    join s2t_fhir.validation_finding_row link
      on link.validation_finding_id = finding.validation_finding_id
    join s2t_fhir.reference_value severity
      on severity.reference_value_id = finding.severity_value_id
    where finding.validation_run_id = v_validation_id
      and link.import_candidate_row_id = v_quarantined.import_candidate_row_id
      and severity.value_code = 'ERROR'
    order by finding.created_at, finding.validation_finding_id
    limit 1;
    if v_opening_finding_id is null then
      raise exception 'FILE_SCHEMA_INVALID: quarantined row lacks a linked ERROR finding'
        using errcode = '23514';
    end if;
    insert into s2t_fhir.quarantine_case (
      import_candidate_row_id, opening_validation_finding_id,
      opened_at, opened_by_principal_id, initiating_human_principal_id
    ) values (
      v_quarantined.import_candidate_row_id, v_opening_finding_id,
      pg_catalog.transaction_timestamp(), p_service_actor_id,
      v_request.uploader_principal_id
    ) returning quarantine_case_id into v_quarantine_case_id;
    insert into s2t_fhir.quarantine_event (
      quarantine_case_id, event_type_value_id, occurred_at,
      actor_principal_id, initiating_human_principal_id, reason
    ) values (
      v_quarantine_case_id, v_quarantine_event_type_id,
      pg_catalog.transaction_timestamp(), p_service_actor_id,
      v_request.uploader_principal_id,
      'Candidate workbook row retained as validation evidence'
    );
  end loop;

  for v_metric in
    select * from (values
      ('CANDIDATE', v_candidate_count, null::text),
      ('ACCEPTED', v_accepted_count, null::text),
      ('WARNING', v_warning_count, 'WARNING'::text),
      ('ERROR', v_error_count, 'ERROR'::text),
      ('QUARANTINED', v_quarantined_count, null::text)
    ) x(metric_code, metric_count, severity_code)
  loop
    v_severity_id := null;
    select rv.reference_value_id into strict v_metric_id
    from s2t_fhir.reference_value rv join s2t_fhir.reference_domain rd using(reference_domain_id)
    where rd.domain_code = 'METRIC_TYPE' and rv.value_code = v_metric.metric_code;
    select rv.reference_value_id into v_severity_id
    from s2t_fhir.reference_value rv join s2t_fhir.reference_domain rd using(reference_domain_id)
    where rd.domain_code = 'SEVERITY' and rv.value_code = v_metric.severity_code;
    insert into s2t_fhir.import_run_metric (
      import_run_id, metric_type_value_id, metric_count, severity_value_id
    ) values (v_request.import_run_id, v_metric_id, v_metric.metric_count, v_severity_id);
  end loop;

  update s2t_fhir.candidate_import_request r
  set validation_run_id = v_validation_id
  where r.candidate_import_request_id = p_request_id;
  v_receipt := pg_catalog.jsonb_build_object(
    'version',1,'requestId',p_request_id,'artifactId',v_request.artifact_id,
    'importRunId',v_request.import_run_id,'validationRunId',v_validation_id,
    'validationAttemptId',p_validation_attempt_id,'storageObjectKey',v_request.storage_object_key,
    'executionFingerprint',pg_catalog.encode(p_execution_fingerprint,'hex'),
    'observedSha256',pg_catalog.encode(p_observed_sha256_digest,'hex'),
    'observedByteSize',p_observed_byte_size);
  if v_clean then
    perform s2t_fhir._transition_candidate_import_request(
      p_request_id, 'VALIDATING', 'READY_TO_PUBLISH', 'VALIDATION_COMPLETED',
      p_service_actor_id, v_request.uploader_principal_id, p_correlation_id,
      null, null, 'candidate-import-validation', 2,
      pg_catalog.jsonb_build_object(
        'provenanceReceipt', v_receipt,
        'validationRunId', v_validation_id, 'outcome', v_outcome,
        'validationAttemptId', p_validation_attempt_id,
        'executionFingerprint', pg_catalog.encode(p_execution_fingerprint, 'hex'),
        'artifactManifestReused', v_manifest_reused)
    );
  else
    v_failure_code := case when v_accepted_count = 0
                           then 'ZERO_ACCEPTED_ROWS'
                           else 'IMPORT_VALIDATION_FAILED' end;
    v_failure_message := case when v_accepted_count = 0
                              then 'Workbook contains no accepted governed rows'
                              else 'Workbook did not satisfy CLEAN_IMPORT' end;
    select rv.reference_value_id into strict v_failed_import_status_id
    from s2t_fhir.reference_value rv join s2t_fhir.reference_domain rd using(reference_domain_id)
    where rd.domain_code = 'IMPORT_RUN_STATUS' and rv.value_code = 'FAILED';
    update s2t_fhir.import_run ir
    set completed_at = pg_catalog.transaction_timestamp(),
        terminal_status_value_id = v_failed_import_status_id,
        failure_summary = v_failure_code
    where ir.import_run_id = v_request.import_run_id
      and ir.completed_at is null;
    update s2t_fhir.candidate_import_request r
    set last_error_reference = pg_catalog.gen_random_uuid()
    where r.candidate_import_request_id = p_request_id;
    perform s2t_fhir._transition_candidate_import_request(
      p_request_id, 'VALIDATING', 'VALIDATION_FAILED', 'VALIDATION_FAILED',
      p_service_actor_id, v_request.uploader_principal_id, p_correlation_id,
      v_failure_message, v_failure_code,
      'candidate-import-validation', 2,
      pg_catalog.jsonb_build_object(
        'provenanceReceipt', v_receipt,
        'validationRunId', v_validation_id, 'outcome', v_outcome,
        'validationAttemptId', p_validation_attempt_id,
        'executionFingerprint', pg_catalog.encode(p_execution_fingerprint, 'hex'),
        'artifactManifestReused', v_manifest_reused)
    );
  end if;
  set constraints all immediate;
  return pg_catalog.jsonb_build_object(
    'requestId', p_request_id,
    'state', case when v_clean then 'READY_TO_PUBLISH' else 'VALIDATION_FAILED' end,
    'validationRunId', v_validation_id, 'outcome', v_outcome,
    'candidateCount', v_candidate_count, 'acceptedCount', v_accepted_count,
    'warningCount', v_warning_count, 'errorCount', v_error_count,
    'quarantinedCount', v_quarantined_count,
    'artifactManifestReused', v_manifest_reused,
    'idempotentReplay', false,
    'errorCode', case when v_clean then null else v_failure_code end);
end
$function$;

revoke all on function s2t_fhir_api._service_complete_candidate_import_validation(uuid,uuid,jsonb,jsonb,jsonb,bytea,bytea,bigint,uuid,uuid)
  from public, anon, authenticated, service_role, s2t_fhir_importer,
       s2t_fhir_api_reader, s2t_fhir_governance_reader;
grant execute on function s2t_fhir_api._service_complete_candidate_import_validation(uuid,uuid,jsonb,jsonb,jsonb,bytea,bytea,bigint,uuid,uuid)
  to service_role, s2t_fhir_importer;
-- No old service entry point may complete an attempt without the byte proof.
drop function s2t_fhir_api._service_complete_candidate_import_validation(uuid,uuid,jsonb,jsonb,jsonb,bytea,uuid,uuid);

alter table s2t_fhir.baseline_action_authorization
  drop constraint baseline_action_authorization_capability_ck,
  add constraint baseline_action_authorization_capability_ck
    check (capability_code in ('S2T_BASELINE_UPLOAD','S2T_BASELINE_PROMOTE','S2T_BASELINE_APPROVE'));

create or replace function s2t_fhir_api._require_authenticated_baseline_capability(
  p_capability_code text
)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_principal_id uuid;
  v_count integer;
begin
  if p_capability_code not in ('S2T_BASELINE_UPLOAD', 'S2T_BASELINE_PROMOTE', 'S2T_BASELINE_APPROVE') then
    raise exception 'unsupported baseline capability %', p_capability_code
      using errcode = '22023';
  end if;

  v_principal_id := s2t_fhir_api._resolve_authenticated_principal();

  select count(*) into v_count
  from s2t_fhir.baseline_action_authorization a
  where a.principal_id = v_principal_id
    and a.capability_code = p_capability_code
    and a.effective_at <= pg_catalog.transaction_timestamp()
    and a.revoked_at is null;

  if v_count = 0 then
    raise exception 'authenticated principal is not authorized for %', p_capability_code
      using errcode = '42501';
  elsif v_count <> 1 then
    raise exception 'authenticated principal authorization for % is ambiguous', p_capability_code
      using errcode = '42501';
  end if;

  return v_principal_id;
end
$function$;

create or replace function s2t_fhir.grant_baseline_action(
  p_principal_id uuid,
  p_capability_code text,
  p_granted_by_principal_id uuid
)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $function$
declare
  v_authorization_id uuid;
begin
  perform s2t_fhir_api._assert_review_actor(p_granted_by_principal_id);

  if p_capability_code not in ('S2T_BASELINE_UPLOAD', 'S2T_BASELINE_PROMOTE', 'S2T_BASELINE_APPROVE') then
    raise exception 'unsupported baseline capability %', p_capability_code
      using errcode = '22023';
  end if;

  if not exists (
    select 1
    from s2t_fhir.principal p
    where p.principal_id = p_principal_id
      and p.external_issuer = 'supabase-auth'
      and p.disabled_at is null
  ) then
    raise exception 'target must be an active Supabase-authenticated principal'
      using errcode = 'P0002';
  end if;

  if exists (
    select 1
    from s2t_fhir.baseline_action_authorization a
    where a.principal_id = p_principal_id
      and a.capability_code = p_capability_code
      and a.revoked_at is null
  ) then
    raise exception 'principal already has active % authorization', p_capability_code
      using errcode = '23505';
  end if;

  insert into s2t_fhir.baseline_action_authorization
    (principal_id, capability_code, effective_at, granted_by_principal_id)
  values
    (p_principal_id, p_capability_code, pg_catalog.transaction_timestamp(),
     p_granted_by_principal_id)
  returning baseline_action_authorization_id into v_authorization_id;

  return v_authorization_id;
end
$function$;

create or replace function s2t_fhir.revoke_baseline_action(
  p_principal_id uuid,
  p_capability_code text,
  p_revoked_by_principal_id uuid
)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $function$
begin
  perform s2t_fhir_api._assert_review_actor(p_revoked_by_principal_id);

  if p_capability_code not in ('S2T_BASELINE_UPLOAD', 'S2T_BASELINE_PROMOTE', 'S2T_BASELINE_APPROVE') then
    raise exception 'unsupported baseline capability %', p_capability_code
      using errcode = '22023';
  end if;

  update s2t_fhir.baseline_action_authorization a
  set revoked_at = pg_catalog.transaction_timestamp(),
      revoked_by_principal_id = p_revoked_by_principal_id
  where a.principal_id = p_principal_id
    and a.capability_code = p_capability_code
    and a.revoked_at is null;

  if not found then
    raise exception 'active % authorization not found', p_capability_code
      using errcode = 'P0002';
  end if;
end
$function$;

-- Only this frozen parser contract is currently supported for automatic approval.
create function s2t_fhir._candidate_approval_provenance(
  p_baseline uuid, p_event uuid
) returns jsonb
language plpgsql volatile security definer set search_path = ''
as $function$
declare
  c s2t_fhir.baseline_candidate_context%rowtype;
  r s2t_fhir.candidate_import_request%rowtype;
  i s2t_fhir.import_run%rowtype;
  a s2t_fhir.artifact%rowtype;
  v s2t_fhir.validation_run%rowtype;
  e s2t_fhir.candidate_import_request_event%rowtype;
  receipt jsonb;
  attempt uuid;
  expected_count bigint;
begin
  c := s2t_fhir._require_current_candidate_context(p_baseline,p_event);
  select * into strict r from s2t_fhir.candidate_import_request
  where current_state='PUBLISHED' and baseline_version_id=p_baseline
    and published_candidate_lifecycle_event_id=p_event and import_run_id=c.import_run_id
    and artifact_id=c.artifact_id;
  select * into strict i from s2t_fhir.import_run where import_run_id=c.import_run_id;
  select * into strict a from s2t_fhir.artifact where artifact_id=c.artifact_id;
  select * into strict v from s2t_fhir.validation_run where validation_run_id=r.validation_run_id;

  if i.import_specification_version <> 'CATO-MEDICATIONREQUEST-XLSX-v1'
     or i.importer_version <> 'exceljs@4.4.0'
     or i.configuration_digest <> pg_catalog.decode('784dcb2eb8c59b2248e23af510602d483126004f4745b6c7e230cc3f23373c7d','hex')
     or r.resource_config_id <> 'medication-request-cato'
     or not exists (select 1 from s2t_fhir.validation_ruleset rs where rs.validation_ruleset_id=v.validation_ruleset_id
                    and rs.ruleset_code='CATO-MEDICATIONREQUEST-XLSX' and rs.version_label='v1')
  then raise exception using errcode='P3206', message='APPROVAL_UNSUPPORTED_EVIDENCE'; end if;

  if i.baseline_version_id <> p_baseline or i.artifact_id <> a.artifact_id
     or i.completed_at is null
     or not exists (
       select 1 from s2t_fhir.reference_value t join s2t_fhir.reference_domain d using(reference_domain_id)
       where t.reference_value_id=i.terminal_status_value_id and d.domain_code='IMPORT_RUN_STATUS' and t.value_code='COMMITTED')
     or not exists (
       select 1 from s2t_fhir.reference_value t join s2t_fhir.reference_domain d using(reference_domain_id)
       where t.reference_value_id=i.import_policy_value_id and d.domain_code='IMPORT_POLICY' and t.value_code='CLEAN_IMPORT')
     or v.import_run_id <> i.import_run_id or v.artifact_id <> a.artifact_id or v.artifact_digest <> a.sha256_digest
     or not exists (
       select 1 from s2t_fhir.reference_value t join s2t_fhir.reference_domain d using(reference_domain_id)
       where t.reference_value_id=v.outcome_value_id and d.domain_code='VALIDATION_OUTCOME'
         and t.value_code=case when v.warning_count=0 then 'PASS' else 'PASS_WITH_WARNINGS' end)
     or v.candidate_count<>v.accepted_count or v.accepted_count<=0 or v.error_count<>0 or v.quarantined_count<>0
     or not exists (
       select 1 from s2t_fhir.baseline_version b join s2t_fhir.mapping_resource_registry rr
         on rr.resource_config_id=r.resource_config_id and rr.is_enabled
       join s2t_fhir.baseline_series bs on bs.baseline_series_id=b.baseline_series_id
       where b.baseline_version_id=p_baseline and b.baseline_series_id=r.baseline_series_id
         and b.import_specification_version=i.import_specification_version
         and bs.source_system=rr.source_system and bs.fhir_resource=rr.fhir_resource
         and bs.source_system='CATO' and bs.fhir_resource='MedicationRequest')
     or (select count(*) from s2t_fhir.baseline_artifact ba
         join s2t_fhir.reference_value t on t.reference_value_id=ba.artifact_role_value_id
         where ba.baseline_version_id=p_baseline and t.value_code='AUTHORITATIVE_SOURCE')<>1
     or not exists (select 1 from s2t_fhir.baseline_artifact ba
                    join s2t_fhir.reference_value t on t.reference_value_id=ba.artifact_role_value_id
                    where ba.baseline_version_id=p_baseline and ba.artifact_id=a.artifact_id
                      and t.value_code='AUTHORITATIVE_SOURCE')
  then raise exception using errcode='P3205', message='APPROVAL_PROVENANCE_INVALID'; end if;

  if not exists (
    select 1 from s2t_fhir.candidate_import_request_event u
    join s2t_fhir.artifact_location l on l.artifact_id=a.artifact_id
      and l.location_uri='s2t-candidate-imports/'||r.storage_object_key
      and l.recorded_at=u.recorded_at and l.actor_principal_id=u.actor_principal_id
      and l.initiating_human_principal_id=r.uploader_principal_id
    join s2t_fhir.reference_value k on k.reference_value_id=l.location_kind_value_id
    join s2t_fhir.reference_value av on av.reference_value_id=l.availability_status_value_id
    where u.candidate_import_request_id=r.candidate_import_request_id and u.event_code='UPLOAD_ACCEPTED'
      and u.detail_json->>'artifactId'=a.artifact_id::text
      and k.value_code='OBJECT_STORAGE' and av.value_code='AVAILABLE')
    or r.storage_object_key<>'medication-request-cato/'||r.candidate_import_request_id::text||'/source.xlsx'
    or nullif(pg_catalog.btrim(a.physical_filename),'') is null
    or nullif(pg_catalog.btrim(r.original_filename),'') is null
    or a.byte_size<>r.declared_byte_size
    or not exists (select 1 from s2t_fhir.candidate_import_request_event pub
                   where pub.candidate_import_request_id=r.candidate_import_request_id
                     and pub.event_code='PUBLICATION_SUCCEEDED'
                     and pub.detail_json->>'newCandidateLifecycleEventId'=p_event::text)
  then raise exception using errcode='P3205', message='APPROVAL_PROVENANCE_INVALID'; end if;

  if not exists (
    select 1 from s2t_fhir.candidate_import_request_event
    where candidate_import_request_id=r.candidate_import_request_id
      and event_code='VALIDATION_COMPLETED' and detail_schema_id='candidate-import-validation'
      and detail_schema_version=2 and detail_json->>'validationRunId'=v.validation_run_id::text
  )
  then raise exception using errcode='P3204', message='APPROVAL_PROVENANCE_RECEIPT_MISSING'; end if;
  select * into strict e from s2t_fhir.candidate_import_request_event
  where candidate_import_request_id=r.candidate_import_request_id and event_code='VALIDATION_COMPLETED';
  if e.detail_json->'provenanceReceipt' is null
  then raise exception using errcode='P3204', message='APPROVAL_PROVENANCE_RECEIPT_MISSING'; end if;

  receipt := e.detail_json->'provenanceReceipt';
  attempt := (e.detail_json->>'validationAttemptId')::uuid;
  if attempt is null or e.actor_principal_id<>v.actor_principal_id or e.recorded_at<>v.completed_at
     or e.detail_json->>'executionFingerprint' is distinct from pg_catalog.encode(v.execution_fingerprint,'hex')
     or receipt is distinct from pg_catalog.jsonb_build_object(
       'version',1,'requestId',r.candidate_import_request_id,'artifactId',a.artifact_id,
       'importRunId',i.import_run_id,'validationRunId',v.validation_run_id,'validationAttemptId',attempt,
       'storageObjectKey',r.storage_object_key,'executionFingerprint',pg_catalog.encode(v.execution_fingerprint,'hex'),
       'observedSha256',pg_catalog.encode(a.sha256_digest,'hex'),'observedByteSize',a.byte_size)
  then raise exception using errcode='P3205', message='APPROVAL_PROVENANCE_INVALID'; end if;

  perform s2t_fhir._assert_candidate_import_materialization_totals(r.candidate_import_request_id);
  if not exists (select 1 from s2t_fhir.candidate_import_staging_batch b
                 where b.candidate_import_request_id=r.candidate_import_request_id and b.validation_attempt_id=attempt
                 having min(b.batch_number)=0 and max(b.batch_number)=count(*)-1 and sum(b.row_count)=v.candidate_count)
     or exists (
       select 1 from s2t_fhir.candidate_import_staging_batch b
       left join s2t_fhir.candidate_import_staging_batch root
         on root.candidate_import_staging_batch_id=b.reused_from_staging_batch_id
       where b.candidate_import_request_id=r.candidate_import_request_id and b.validation_attempt_id=attempt
         and b.reused_from_staging_batch_id is not null and (
           root.candidate_import_staging_batch_id is null or root.reused_from_staging_batch_id is not null
           or (root.candidate_import_request_id,root.batch_number,root.batch_digest,root.row_count,root.encoded_byte_size)
           is distinct from (b.candidate_import_request_id,b.batch_number,b.batch_digest,b.row_count,b.encoded_byte_size)))
  then raise exception using errcode='P3205', message='APPROVAL_PROVENANCE_INVALID'; end if;

  -- Expand the versioned, deliberately discontiguous governed ranges.
  with ranges(sheet,kind,last_col,first_row,last_row,header_row,candidate_range,columns,rows) as (values
    ('S2T MedicationRequestCato','ELEMENT_MAPPING','Q',2,239,1,'A2:Q239','A:Q',238),
    ('Cato Status Mapping','STATUS_MAPPING_RULE','H',7,13,5,'A7:H13;A15:H15;A17:H17','A:H',9),
    ('Cato Status Mapping','STATUS_MAPPING_RULE','H',15,15,5,'A7:H13;A15:H15;A17:H17','A:H',9),
    ('Cato Status Mapping','STATUS_MAPPING_RULE','H',17,17,5,'A7:H13;A15:H15;A17:H17','A:H',9),
    ('הנחיות נוספות מעודכן','GOVERNANCE_GUIDANCE','F',3,7,2,'A3:F7;A9:F49','A:F',46),
    ('הנחיות נוספות מעודכן','GOVERNANCE_GUIDANCE','F',9,49,2,'A3:F7;A9:F49','A:F',46)
  ), expected as (
    select q.*, n, pg_catalog.format('A%s:%s%s',n,last_col,n) as coord
    from ranges q cross join lateral pg_catalog.generate_series(first_row,last_row) n
  )
  select count(*) into expected_count from expected x
  join s2t_fhir.artifact_sheet_manifest sm on sm.artifact_id=a.artifact_id and sm.sheet_name=x.sheet
    and sm.is_present and sm.is_authoritative and sm.header_row_number=x.header_row
    and sm.candidate_range=x.candidate_range and sm.governed_column_range=x.columns
    and sm.candidate_row_count=x.rows and sm.manifest_schema_id='candidate-import-sheet-manifest'
    and sm.manifest_schema_version='v1'
  join s2t_fhir.reference_value sc on sc.reference_value_id=sm.sheet_classification_value_id
    and sc.value_code='AUTHORITATIVE'
  join s2t_fhir.import_candidate_row sr on sr.import_run_id=i.import_run_id
    and sr.source_sheet_name=x.sheet and sr.source_row_number=x.n and sr.source_cell_range=x.coord
  join s2t_fhir.reference_value mk on mk.reference_value_id=sr.mapping_kind_value_id and mk.value_code=x.kind
  join s2t_fhir.reference_value disp on disp.reference_value_id=sr.candidate_disposition_value_id
    and disp.value_code='ACCEPTED'
  join s2t_fhir.mapping_record m on m.import_candidate_row_id=sr.import_candidate_row_id
    and m.baseline_version_id=p_baseline and m.mapping_kind_value_id=sr.mapping_kind_value_id
  join s2t_fhir.logical_mapping_identity li on li.logical_mapping_identity_id=m.logical_mapping_identity_id
    and li.logical_key=sr.calculated_logical_key and li.key_algorithm_version=sr.logical_key_algorithm_version
    and li.key_components_json=sr.logical_key_components_json and li.mapping_kind_value_id=sr.mapping_kind_value_id
    and li.source_system='CATO' and li.fhir_resource='MedicationRequest'
  where sr.raw_schema_id='candidate-import-raw-row' and sr.raw_schema_version='v1'
    and sr.raw_source_row->>'schema'='candidate-import-raw-row-v1'
    and sr.raw_source_row->>'sheet'=x.sheet and sr.raw_source_row->>'row'=x.n::text
    and sr.raw_source_row->>'range'=x.coord
    and pg_catalog.jsonb_array_length(sr.raw_source_row->'orderedRawCells')=pg_catalog.ascii(x.last_col)-64
    and pg_catalog.octet_length(sr.source_row_hash)=32
    and sr.calculated_logical_key='me:v1:'||pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to((
      select pg_catalog.string_agg(t.value,'|' order by t.ordinality)
      from pg_catalog.jsonb_array_elements_text(sr.logical_key_components_json->'canonicalTuple')
        with ordinality t(value,ordinality)
    ),'UTF8')),'hex')
    and sr.normalization_algorithm_version='nfkc-ws-v1' and sr.logical_key_algorithm_version='v1'
    and case x.kind
      when 'ELEMENT_MAPPING' then exists (select 1 from s2t_fhir.element_mapping z where z.mapping_record_id=m.mapping_record_id)
      when 'STATUS_MAPPING_RULE' then exists (select 1 from s2t_fhir.status_mapping_rule z where z.mapping_record_id=m.mapping_record_id)
      else exists (select 1 from s2t_fhir.governance_guidance z where z.mapping_record_id=m.mapping_record_id)
    end;

  if expected_count<>238+9+46 or v.candidate_count<>expected_count
     or (select count(*) from s2t_fhir.import_candidate_row sr where sr.import_run_id=i.import_run_id)<>expected_count
     or (select count(distinct sr.source_row_hash) from s2t_fhir.import_candidate_row sr
         where sr.import_run_id=i.import_run_id)<>expected_count
     or (select count(*) from s2t_fhir.artifact_sheet_manifest sm where sm.artifact_id=a.artifact_id and sm.is_authoritative)<>3
     or exists (select 1 from s2t_fhir.artifact_sheet_manifest sm where sm.artifact_id=a.artifact_id
                and not sm.is_authoritative and sm.candidate_row_count is not null)
     or (select count(*) from s2t_fhir.validation_finding f where f.validation_run_id=v.validation_run_id)<>v.warning_count
     or exists (
       select 1 from s2t_fhir.validation_finding f
       join s2t_fhir.reference_value sev on sev.reference_value_id=f.severity_value_id
       left join s2t_fhir.validation_rule rule on rule.validation_rule_id=f.validation_rule_id
       where f.validation_run_id=v.validation_run_id and (sev.value_code not in ('WARNING','ACCEPTED_EXCEPTION')
         or rule.validation_ruleset_id is distinct from v.validation_ruleset_id
         or not exists (select 1 from s2t_fhir.validation_finding_row fl
                        where fl.validation_finding_id=f.validation_finding_id)
         or exists (select 1 from s2t_fhir.validation_finding_row fl
                    join s2t_fhir.import_candidate_row sr using(import_candidate_row_id)
                    where fl.validation_finding_id=f.validation_finding_id and sr.import_run_id<>i.import_run_id)))
  then raise exception using errcode='P3205', message='APPROVAL_PROVENANCE_INVALID'; end if;

  return pg_catalog.jsonb_build_object(
    'requestId',r.candidate_import_request_id,'importRunId',i.import_run_id,
    'artifactId',a.artifact_id,'artifactDigest',pg_catalog.encode(a.sha256_digest,'hex'),
    'validationRunId',v.validation_run_id,'rulesetId',v.validation_ruleset_id,
    'receiptEventId',e.candidate_import_request_event_id,'configurationDigest',pg_catalog.encode(i.configuration_digest,'hex'),
    'governedRowCount',expected_count);
exception
  when no_data_found or too_many_rows or check_violation or invalid_text_representation or invalid_parameter_value then
    raise exception using errcode='P3205', message='APPROVAL_PROVENANCE_INVALID';
end
$function$;

create function s2t_fhir._candidate_approval_review(p_baseline uuid,p_event uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $function$
  with counts as (
    select count(*) as total, count(*) filter (
      where r.review_status='REVIEWED' and e.review_target_lifecycle_event_id=p_event) as reviewed
    from s2t_fhir_api._candidate_mapping_nodes(p_baseline,p_event) n
    left join s2t_fhir.current_mapping_review r
      on r.baseline_version_id=p_baseline and r.mapping_record_id=n.mapping_record_id
    left join s2t_fhir.mapping_review_event e on e.mapping_review_event_id=r.mapping_review_event_id
  ), sessions as (
    select count(*) filter (where ended_at is not null) as closed,
           count(*) filter (where ended_at is null) as open
    from s2t_fhir.review_session where baseline_version_id=p_baseline and review_target_lifecycle_event_id=p_event
  )
  select pg_catalog.jsonb_build_object('total',total,'completed',reviewed,'closedSessionCount',closed,
    'openSessionCount',open,'complete',total>0 and total=reviewed and closed>0 and open=0)
  from counts cross join sessions
$function$;

create function s2t_fhir._candidate_approval_gate_definition()
returns uuid
language plpgsql stable security definer set search_path = ''
as $function$
declare v_definition uuid;
begin
  select release_gate_definition_id into v_definition from s2t_fhir.release_gate_definition
  where gate_code='BASELINE_IMPORT' and version_label='v1';
  if v_definition is null or (
    select pg_catalog.array_agg(requirement_code order by requirement_code)
    from s2t_fhir.release_gate_requirement where release_gate_definition_id=v_definition
  ) is distinct from array[
    'AUTHORITATIVE_ARTIFACT_REGISTERED','GOVERNANCE_APPROVED','PROVENANCE_RECONCILED','VALIDATION_COMPLETED']
  or exists (select 1 from s2t_fhir.release_gate_requirement
             where release_gate_definition_id=v_definition and not is_blocking)
  then raise exception using errcode='P3206',message='APPROVAL_UNSUPPORTED_GATE'; end if;
  return v_definition;
end
$function$;

create function s2t_fhir_api.get_candidate_approval_state(
  p_candidate_baseline_version_id uuid, p_expected_candidate_lifecycle_event_id uuid
) returns jsonb
language plpgsql volatile security definer set search_path = ''
as $function$
declare
  actor uuid := s2t_fhir_api._resolve_authenticated_principal();
  can_review boolean;
  can_promote boolean;
  can_approve boolean;
  review jsonb;
  evidence jsonb;
  existing jsonb;
  blockers text[] := array[]::text[];
  blocker text;
begin
  select s.can_review_candidate,s.can_promote_candidate into strict can_review,can_promote
  from s2t_fhir_api._candidate_ui_capability_state(actor) s;
  can_approve := s2t_fhir._candidate_ui_approval_capability(actor);
  if not (can_approve or can_review or can_promote) then
    raise exception using errcode='P3201',message='APPROVAL_CAPABILITY_REQUIRED';
  end if;
  if not can_approve then blockers := pg_catalog.array_append(blockers,'APPROVAL_CAPABILITY_REQUIRED'); end if;

  begin
    perform s2t_fhir._require_current_candidate_context(p_candidate_baseline_version_id,p_expected_candidate_lifecycle_event_id);
    review := s2t_fhir._candidate_approval_review(p_candidate_baseline_version_id,p_expected_candidate_lifecycle_event_id);
  exception when sqlstate '40001' or check_violation or foreign_key_violation or invalid_parameter_value then
    raise exception using errcode='P3202',message='APPROVAL_STALE_CANDIDATE';
  end;
  if not (review->>'complete')::boolean then blockers := pg_catalog.array_append(blockers,'APPROVAL_REVIEW_INCOMPLETE'); end if;
  begin
    evidence := s2t_fhir._candidate_approval_provenance(p_candidate_baseline_version_id,p_expected_candidate_lifecycle_event_id);
    perform s2t_fhir._candidate_approval_gate_definition();
  exception when sqlstate 'P3204' or sqlstate 'P3205' or sqlstate 'P3206' then
    get stacked diagnostics blocker=message_text;
    blockers := pg_catalog.array_append(blockers,blocker);
  end;

  select pg_catalog.jsonb_build_object(
    'governanceActionId',x.governance_action_id,'releaseGateEvaluationId',g.release_gate_evaluation_id,
    'importRunId',evidence->>'importRunId','validationRunId',g.validation_run_id)
  into existing
  from s2t_fhir.current_release_gate_evaluation g
  join s2t_fhir.release_gate_result gr using(release_gate_evaluation_id)
  join s2t_fhir.release_gate_requirement q using(release_gate_requirement_id)
  join s2t_fhir.governance_action x on x.governance_action_id=g.governance_action_id
  join s2t_fhir.governance_item item using(governance_item_id)
  join s2t_fhir.reference_value outcome on outcome.reference_value_id=g.gate_outcome_value_id
  where g.baseline_version_id=p_candidate_baseline_version_id
    and outcome.value_code='PASSED'
    and (select count(*) from s2t_fhir.release_gate_evaluation ge
         where ge.baseline_version_id=p_candidate_baseline_version_id)=1
    and q.requirement_code='PROVENANCE_RECONCILED'
    and gr.evidence_json=evidence||pg_catalog.jsonb_build_object('candidateLifecycleEventId',p_expected_candidate_lifecycle_event_id)
    and item.baseline_version_id=p_candidate_baseline_version_id and item.item_code='CANDIDATE_RELEASE_APPROVAL'
    and (s2t_fhir._candidate_promotion_governance_state(g.baseline_version_id,g.release_gate_evaluation_id)->>'governanceActionId')::uuid=x.governance_action_id
    and (s2t_fhir._candidate_promotion_governance_state(g.baseline_version_id,g.release_gate_evaluation_id)->>'complete')::boolean;

  if existing is null and (
    exists (select 1 from s2t_fhir.release_gate_evaluation where baseline_version_id=p_candidate_baseline_version_id)
    or exists (
      select 1 from s2t_fhir.governance_item i
      left join s2t_fhir.governance_action a using(governance_item_id)
      where i.baseline_version_id=p_candidate_baseline_version_id
        and i.item_code='CANDIDATE_RELEASE_APPROVAL' and a.governance_action_id is not null
        and not exists (select 1 from s2t_fhir.governance_action n
                        where n.supersedes_action_id=a.governance_action_id)
      group by i.governance_item_id having count(*)<>1
        or not pg_catalog.bool_and(exists (select 1 from s2t_fhir.reference_value t
                                           where t.reference_value_id=a.action_type_value_id and t.value_code='PROPOSED')))
  ) then blockers := pg_catalog.array_append(blockers,'APPROVAL_EVIDENCE_CONFLICT'); end if;

  return pg_catalog.jsonb_build_object(
    'candidateBaselineVersionId',p_candidate_baseline_version_id,
    'candidateLifecycleEventId',p_expected_candidate_lifecycle_event_id,
    'canApproveCandidate',can_approve,'review',review,'provenanceReady',evidence is not null,
    'blockers',blockers,'approval',existing);
end
$function$;

create function s2t_fhir_api.approve_candidate_for_promotion(
  p_candidate_baseline_version_id uuid, p_expected_candidate_lifecycle_event_id uuid, p_rationale text
) returns jsonb
language plpgsql volatile security definer set search_path = ''
as $function$
declare
  actor uuid;
  rationale text := pg_catalog.regexp_replace(p_rationale,'^[[:space:]]+|[[:space:]]+$','','g');
  c s2t_fhir.baseline_candidate_context%rowtype;
  evidence jsonb;
  definition uuid;
  prior_gate s2t_fhir.release_gate_evaluation%rowtype;
  item uuid;
  prior_action s2t_fhir.governance_action%rowtype;
  action_id uuid;
  gate_id uuid;
  approved_type uuid;
  classification uuid;
  passed_gate uuid;
  passed_result uuid;
  validation_id uuid;
  result_data jsonb;
begin
  begin
    actor := s2t_fhir_api._require_authenticated_baseline_capability('S2T_BASELINE_APPROVE');
  exception when insufficient_privilege then
    raise exception using errcode='P3201',message='APPROVAL_CAPABILITY_REQUIRED';
  end;
  if not exists (select 1 from s2t_fhir.principal p join s2t_fhir.reference_value k
                 on k.reference_value_id=p.principal_kind_value_id
                 where p.principal_id=actor and k.value_code='HUMAN' and p.disabled_at is null)
  then raise exception using errcode='P3201',message='APPROVAL_CAPABILITY_REQUIRED'; end if;
  if nullif(rationale,'') is null or pg_catalog.char_length(rationale)>4000 then
    raise exception using errcode='P3200',message='APPROVAL_RATIONALE_INVALID';
  end if;
  if pg_catalog.current_setting('transaction_isolation')<>'read committed' then
    raise exception using errcode='P3207',message='APPROVAL_EVIDENCE_CONFLICT';
  end if;
  begin
    c := s2t_fhir._lock_current_candidate_context(p_candidate_baseline_version_id,p_expected_candidate_lifecycle_event_id);
  exception when sqlstate '40001' or check_violation or foreign_key_violation or invalid_parameter_value then
    raise exception using errcode='P3202',message='APPROVAL_STALE_CANDIDATE';
  end;
  -- The series lock serializes Candidate review and replacement. Follow the
  -- activation path's relative order for shared rows before governance.
  perform 1 from s2t_fhir.baseline_version where baseline_version_id=c.baseline_version_id for update;
  perform 1 from s2t_fhir.baseline_candidate_context where candidate_lifecycle_event_id=c.candidate_lifecycle_event_id for update;
  perform 1 from s2t_fhir.baseline_artifact where baseline_version_id=c.baseline_version_id and artifact_id=c.artifact_id for update;
  perform 1 from s2t_fhir.artifact where artifact_id=c.artifact_id for share;
  perform 1 from s2t_fhir.import_run where import_run_id=c.import_run_id for update;
  perform 1 from s2t_fhir.baseline_action_authorization az join s2t_fhir.principal p using(principal_id)
  where az.principal_id=actor and az.capability_code='S2T_BASELINE_APPROVE'
    and az.effective_at<=pg_catalog.transaction_timestamp() and az.revoked_at is null and p.disabled_at is null
  for share of az,p;
  if not found then raise exception using errcode='P3201',message='APPROVAL_CAPABILITY_REQUIRED'; end if;

  if not (s2t_fhir._candidate_approval_review(c.baseline_version_id,c.candidate_lifecycle_event_id)->>'complete')::boolean then
    raise exception using errcode='P3203',message='APPROVAL_REVIEW_INCOMPLETE';
  end if;
  evidence := s2t_fhir._candidate_approval_provenance(c.baseline_version_id,c.candidate_lifecycle_event_id)
    || pg_catalog.jsonb_build_object('candidateLifecycleEventId',c.candidate_lifecycle_event_id);
  validation_id := (evidence->>'validationRunId')::uuid;
  perform 1 from s2t_fhir.validation_run where validation_run_id=validation_id for update;
  -- Block requirement changes without taking an exclusive lock shared by
  -- independent series approvals. Ordinary gate result inserts take FK reads.
  lock table s2t_fhir.release_gate_requirement in share mode;
  definition := s2t_fhir._candidate_approval_gate_definition();

  if (select count(*) from s2t_fhir.release_gate_evaluation where baseline_version_id=c.baseline_version_id)>1 then
    raise exception using errcode='P3207',message='APPROVAL_EVIDENCE_CONFLICT';
  end if;
  select * into prior_gate from s2t_fhir.release_gate_evaluation
  where baseline_version_id=c.baseline_version_id for update;
  if prior_gate.release_gate_evaluation_id is not null then
    perform 1 from s2t_fhir.release_gate_result
    where release_gate_evaluation_id=prior_gate.release_gate_evaluation_id
    order by release_gate_result_id for update;
  end if;

  select governance_item_id into item from s2t_fhir.governance_item
  where baseline_version_id=c.baseline_version_id and item_code='CANDIDATE_RELEASE_APPROVAL' for update;
  if item is not null then
    if not exists (select 1 from s2t_fhir.governance_item gi
                   join s2t_fhir.reference_value k on k.reference_value_id=gi.classification_value_id
                   where gi.governance_item_id=item and k.value_code='GOVERNANCE_DECISION') then
      raise exception using errcode='P3207',message='APPROVAL_EVIDENCE_CONFLICT';
    end if;
    if (select count(*) from s2t_fhir.governance_action a where a.governance_item_id=item
        and not exists (select 1 from s2t_fhir.governance_action n where n.supersedes_action_id=a.governance_action_id))>1 then
      raise exception using errcode='P3207',message='APPROVAL_EVIDENCE_CONFLICT';
    end if;
    select * into prior_action from s2t_fhir.governance_action a where a.governance_item_id=item
      and not exists (select 1 from s2t_fhir.governance_action n where n.supersedes_action_id=a.governance_action_id)
    for update;
    if not found and exists (select 1 from s2t_fhir.governance_action a where a.governance_item_id=item) then
      raise exception using errcode='P3207',message='APPROVAL_EVIDENCE_CONFLICT';
    end if;
  end if;

  result_data := pg_catalog.jsonb_build_object('candidateBaselineVersionId',c.baseline_version_id,
    'candidateLifecycleEventId',c.candidate_lifecycle_event_id,'importRunId',c.import_run_id,'validationRunId',validation_id);
  if prior_gate.release_gate_evaluation_id is not null then
    if prior_gate.release_gate_definition_id=definition and prior_gate.validation_run_id=validation_id
       and prior_gate.artifact_id=c.artifact_id and prior_gate.artifact_digest=pg_catalog.decode(evidence->>'artifactDigest','hex')
       and prior_gate.governance_action_id=prior_action.governance_action_id
       and prior_gate.actor_principal_id=actor and prior_action.actor_principal_id=actor
       and prior_action.rationale=rationale
       and (s2t_fhir._candidate_promotion_governance_state(c.baseline_version_id,prior_gate.release_gate_evaluation_id)->>'complete')::boolean
       and exists (select 1 from s2t_fhir.current_release_gate_evaluation g
                   join s2t_fhir.reference_value rv on rv.reference_value_id=g.gate_outcome_value_id
                   where g.release_gate_evaluation_id=prior_gate.release_gate_evaluation_id and rv.value_code='PASSED')
       and exists (select 1 from s2t_fhir.release_gate_result gr
                   join s2t_fhir.release_gate_requirement q using(release_gate_requirement_id)
                   where gr.release_gate_evaluation_id=prior_gate.release_gate_evaluation_id
                     and q.requirement_code='PROVENANCE_RECONCILED' and gr.evidence_json=evidence)
    then
      perform s2t_fhir.assert_release_gate_evaluation_integrity(prior_gate.release_gate_evaluation_id);
      return result_data||pg_catalog.jsonb_build_object('governanceActionId',prior_action.governance_action_id,
         'releaseGateEvaluationId',prior_gate.release_gate_evaluation_id,'reusedExistingEvidence',true);
    end if;
    raise exception using errcode='P3207',message='APPROVAL_EVIDENCE_CONFLICT';
  end if;
  if prior_action.governance_action_id is not null and not exists (
    select 1 from s2t_fhir.reference_value k where k.reference_value_id=prior_action.action_type_value_id
      and k.value_code='PROPOSED'
  ) then raise exception using errcode='P3207',message='APPROVAL_EVIDENCE_CONFLICT'; end if;

  select k.reference_value_id into strict approved_type from s2t_fhir.reference_value k
    join s2t_fhir.reference_domain d using(reference_domain_id)
    where d.domain_code='GOVERNANCE_ACTION_TYPE' and k.value_code='APPROVED'
      and k.effective_at<=pg_catalog.transaction_timestamp() and k.retired_at is null;
  select k.reference_value_id into strict classification from s2t_fhir.reference_value k
    join s2t_fhir.reference_domain d using(reference_domain_id)
    where d.domain_code='GOVERNANCE_CLASSIFICATION' and k.value_code='GOVERNANCE_DECISION'
      and k.effective_at<=pg_catalog.transaction_timestamp() and k.retired_at is null;
  select k.reference_value_id into strict passed_gate from s2t_fhir.reference_value k
    join s2t_fhir.reference_domain d using(reference_domain_id)
    where d.domain_code='RELEASE_GATE_OUTCOME' and k.value_code='PASSED'
      and k.effective_at<=pg_catalog.transaction_timestamp() and k.retired_at is null;
  select k.reference_value_id into strict passed_result from s2t_fhir.reference_value k
    join s2t_fhir.reference_domain d using(reference_domain_id)
    where d.domain_code='REQUIREMENT_OUTCOME' and k.value_code='PASSED'
      and k.effective_at<=pg_catalog.transaction_timestamp() and k.retired_at is null;

  if item is null then
    insert into s2t_fhir.governance_item (baseline_version_id,item_code,classification_value_id,title,created_by_principal_id)
    values(c.baseline_version_id,'CANDIDATE_RELEASE_APPROVAL',classification,'Candidate release approval',actor)
    returning governance_item_id into item;
  end if;
  insert into s2t_fhir.governance_action (governance_item_id,action_type_value_id,occurred_at,
    actor_principal_id,initiating_human_principal_id,supersedes_action_id,rationale)
  values(item,approved_type,pg_catalog.transaction_timestamp(),actor,actor,prior_action.governance_action_id,rationale)
  returning governance_action_id into action_id;

  -- All four requirements have independent checks above: authoritative
  -- artifact, pinned completed validation, exact provenance, and human action.
  set constraints s2t_fhir.release_evaluation_integrity_trg,
                  s2t_fhir.release_result_integrity_trg deferred;
  insert into s2t_fhir.release_gate_evaluation(baseline_version_id,release_gate_definition_id,artifact_id,
    artifact_digest,validation_ruleset_id,validation_run_id,gate_outcome_value_id,evaluated_at,
    actor_principal_id,initiating_human_principal_id,governance_action_id,summary)
  values(c.baseline_version_id,definition,c.artifact_id,pg_catalog.decode(evidence->>'artifactDigest','hex'),
    (evidence->>'rulesetId')::uuid,validation_id,passed_gate,pg_catalog.transaction_timestamp(),
    actor,actor,action_id,'Candidate approval and independently verified provenance')
  returning release_gate_evaluation_id into gate_id;

  insert into s2t_fhir.release_gate_result (release_gate_evaluation_id,release_gate_requirement_id,
    requirement_outcome_value_id,governance_action_id,evidence_json)
  select gate_id,q.release_gate_requirement_id,passed_result,
    case when q.requirement_code='GOVERNANCE_APPROVED' then action_id end,
    case q.requirement_code
      when 'GOVERNANCE_APPROVED' then pg_catalog.jsonb_build_object('approvalActionId',action_id)
      when 'AUTHORITATIVE_ARTIFACT_REGISTERED' then pg_catalog.jsonb_build_object(
        'artifactId',c.artifact_id,'artifactDigest',evidence->>'artifactDigest')
      when 'VALIDATION_COMPLETED' then pg_catalog.jsonb_build_object('validationRunId',validation_id)
      when 'PROVENANCE_RECONCILED' then evidence
    end
  from s2t_fhir.release_gate_requirement q where q.release_gate_definition_id=definition;
  set constraints s2t_fhir.release_evaluation_integrity_trg,
                  s2t_fhir.release_result_integrity_trg immediate;
  perform s2t_fhir.assert_release_gate_evaluation_integrity(gate_id);

  -- The existing gate projection can hide a pinned run if a different run
  -- ranks first. Reject rather than silently substitute a different run.
  if not exists (select 1 from s2t_fhir.current_release_gate_evaluation where release_gate_evaluation_id=gate_id)
     or not (s2t_fhir._candidate_promotion_governance_state(c.baseline_version_id,gate_id)->>'complete')::boolean
  then raise exception using errcode='P3207',message='APPROVAL_EVIDENCE_CONFLICT'; end if;
  return result_data||pg_catalog.jsonb_build_object('governanceActionId',action_id,
     'releaseGateEvaluationId',gate_id,'reusedExistingEvidence',false);
exception
  when insufficient_privilege then
    raise exception using errcode='P3201',message='APPROVAL_CAPABILITY_REQUIRED';
  when unique_violation or serialization_failure or deadlock_detected then
    raise exception using errcode='P3207',message='APPROVAL_EVIDENCE_CONFLICT';
  when no_data_found or too_many_rows or check_violation or foreign_key_violation then
    raise exception using errcode='P3205',message='APPROVAL_PROVENANCE_INVALID';
end
$function$;

create function s2t_fhir._candidate_ui_approval_capability(p_principal uuid)
returns boolean
language sql stable security definer set search_path = ''
as $function$
  select count(*)=1
  from s2t_fhir.baseline_action_authorization a
  join s2t_fhir.principal p using(principal_id)
  join s2t_fhir.reference_value k on k.reference_value_id=p.principal_kind_value_id
  where a.principal_id=p_principal and p.disabled_at is null and k.value_code='HUMAN'
    and a.capability_code='S2T_BASELINE_APPROVE'
    and a.revoked_at is null and a.effective_at<=pg_catalog.transaction_timestamp()
$function$;

create or replace function s2t_fhir_api.get_my_candidate_ui_capabilities()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_principal_id uuid;
  v_can_review boolean;
  v_can_promote boolean;
  v_can_upload boolean;
  v_can_approve boolean;
begin
  v_principal_id := s2t_fhir_api._resolve_authenticated_principal();
  select c.can_review_candidate, c.can_promote_candidate
    into strict v_can_review, v_can_promote
  from s2t_fhir_api._candidate_ui_capability_state(v_principal_id) c;
  v_can_upload := s2t_fhir._candidate_ui_upload_capability(v_principal_id);
  v_can_approve := s2t_fhir._candidate_ui_approval_capability(v_principal_id);
  return pg_catalog.jsonb_build_object(
    'canReviewCandidate', v_can_review,
    'canPromoteCandidate', v_can_promote,
    'canUploadCandidate', v_can_upload,
    'canApproveCandidate', v_can_approve
  );
end
$function$;

create or replace function s2t_fhir_api.get_candidate_ui_context(
  p_resource_config_id text
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_principal_id uuid;
  v_can_review boolean;
  v_can_promote boolean;
  v_can_upload boolean;
  v_can_approve boolean;
begin
  v_principal_id := s2t_fhir_api._resolve_authenticated_principal();
  select c.can_review_candidate, c.can_promote_candidate
    into strict v_can_review, v_can_promote
  from s2t_fhir_api._candidate_ui_capability_state(v_principal_id) c;
  v_can_upload := s2t_fhir._candidate_ui_upload_capability(v_principal_id);
  v_can_approve := s2t_fhir._candidate_ui_approval_capability(v_principal_id);
  if not v_can_review and not v_can_promote and not v_can_upload and not v_can_approve then
    raise exception 'CAPABILITY_REQUIRED: authenticated principal lacks Candidate UI access'
      using errcode = '42501';
  end if;
  return s2t_fhir_api._candidate_ui_snapshot(p_resource_config_id);
end
$function$;

revoke all on function
  s2t_fhir._candidate_ui_approval_capability(uuid),
  s2t_fhir._candidate_approval_provenance(uuid,uuid),
  s2t_fhir._candidate_approval_review(uuid,uuid),
  s2t_fhir._candidate_approval_gate_definition(),
  s2t_fhir_api.get_candidate_approval_state(uuid,uuid),
  s2t_fhir_api.approve_candidate_for_promotion(uuid,uuid,text)
from public, anon, authenticated, service_role, s2t_fhir_importer,
     s2t_fhir_api_reader, s2t_fhir_governance_reader;
grant execute on function s2t_fhir_api.get_candidate_approval_state(uuid,uuid),
  s2t_fhir_api.approve_candidate_for_promotion(uuid,uuid,text) to authenticated;

commit;
