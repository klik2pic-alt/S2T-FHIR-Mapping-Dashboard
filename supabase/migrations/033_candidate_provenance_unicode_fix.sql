-- Repair the two CATO v1 sheet literals without changing the provenance policy.
begin;

set local role s2t_fhir_owner;

create or replace function s2t_fhir._candidate_approval_provenance(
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
    (U&'\05D4\05E0\05D7\05D9\05D5\05EA \05E0\05D5\05E1\05E4\05D5\05EA \05DE\05E2\05D5\05D3\05DB\05DF','GOVERNANCE_GUIDANCE','F',3,7,2,'A3:F7;A9:F49','A:F',46),
    (U&'\05D4\05E0\05D7\05D9\05D5\05EA \05E0\05D5\05E1\05E4\05D5\05EA \05DE\05E2\05D5\05D3\05DB\05DF','GOVERNANCE_GUIDANCE','F',9,49,2,'A3:F7;A9:F49','A:F',46)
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

commit;
