-- Post-publication TEST evidence, before any baseline approval or Promotion.
with expected(request_id,new_id,previous_id,active_id,active_event,artifact_id,import_id,validation_id,sha256) as (
  values ('4f8541bd-05bc-4ff3-9911-8d5c6ed036fc'::uuid,'4fc4a479-c131-4fad-ba0b-207208958250'::uuid,
    '02ae7fba-e819-4491-9fc8-b1f08a40e739'::uuid,'8d088953-0f9c-5795-a365-f4b41ba6a493'::uuid,
    '743e665a-f32c-5a1c-b84c-409ea42c8fa6'::uuid,'e349b145-1359-4914-a5b9-5e5db00f2a1f'::uuid,
    '0c2800c2-901c-4680-9bf6-5953b6317406'::uuid,'de0afe08-553b-4213-be74-2ed08203f402'::uuid,
    '766d1b1e31d00eb6931d70db1ed84ae87c58b554a3e02dabc319497c42696e05')
), facts as (
  select x.*,r.current_state,r.published_candidate_lifecycle_event_id as candidate_event,
         encode(a.sha256_digest,'hex') as registered_sha256,a.byte_size as registered_byte_size,
         v.candidate_count,v.accepted_count,v.warning_count,v.error_count,v.quarantined_count,
         e.detail_schema_version,e.detail_json->'artifactManifestReused' as artifact_manifest_reused,
         e.detail_json->'provenanceReceipt' as receipt,
         coalesce(r.current_state='PUBLISHED' and r.version_label='TEST-M032-PROVENANCE-01'
           and (r.baseline_version_id,r.artifact_id,r.import_run_id,r.validation_run_id)
               =(x.new_id,x.artifact_id,x.import_id,x.validation_id),false) as request_published,
         coalesce(r.series_id_matches,false) and l.candidate_exact as candidate_current,
         coalesce(r.series_id_matches,false) and l.previous_exact as previous_superseded,
         coalesce(r.series_id_matches,false) and l.active_exact as active_unchanged,
         coalesce(e.event_count=1 and e.detail_schema_id='candidate-import-validation'
           and e.detail_schema_version=2 and e.detail_json->>'validationRunId'=x.validation_id::text
           and e.detail_json->>'executionFingerprint'=encode(v.execution_fingerprint,'hex')
           and nullif(e.detail_json->>'validationAttemptId','') is not null
           and v.import_run_id=x.import_id and v.artifact_id=x.artifact_id
           and v.artifact_digest=a.sha256_digest and encode(a.sha256_digest,'hex')=x.sha256
           and a.byte_size=17439 and a.byte_size=r.declared_byte_size
           and e.detail_json->'provenanceReceipt'=jsonb_build_object(
             'version',1,'requestId',x.request_id,'artifactId',x.artifact_id,'importRunId',x.import_id,
             'validationRunId',x.validation_id,'validationAttemptId',e.detail_json->>'validationAttemptId',
             'storageObjectKey',r.storage_object_key,'executionFingerprint',encode(v.execution_fingerprint,'hex'),
             'observedSha256',encode(a.sha256_digest,'hex'),'observedByteSize',a.byte_size),false) as receipt_matches,
         not exists (
           select 1 from s2t_fhir.governance_item g
           join s2t_fhir.governance_action ga using(governance_item_id)
           join s2t_fhir.reference_value s on s.reference_value_id=ga.action_type_value_id
           where g.baseline_version_id=x.new_id and s.value_code='APPROVED'
         ) as no_baseline_approval,
         not exists (
           select 1 from s2t_fhir.release_gate_evaluation g
           join s2t_fhir.reference_value s on s.reference_value_id=g.gate_outcome_value_id
           where g.baseline_version_id=x.new_id and s.value_code='PASSED'
         ) as no_passing_gate,
         not exists (select 1 from s2t_fhir.baseline_activation_context ac where ac.baseline_version_id=x.new_id)
         and not exists (
           select 1 from s2t_fhir.baseline_lifecycle_event le
           join s2t_fhir.reference_value s on s.reference_value_id=le.lifecycle_status_value_id
           where le.baseline_version_id=x.new_id and s.value_code='ACTIVE'
         ) as no_promotion
  from expected x
  left join lateral (
    select q.*,b.baseline_series_id=q.baseline_series_id as series_id_matches
    from s2t_fhir.candidate_import_request q
    join s2t_fhir.baseline_version b on b.baseline_version_id=q.baseline_version_id
    where q.candidate_import_request_id=x.request_id
  ) r on true
  left join s2t_fhir.artifact a on a.artifact_id=x.artifact_id
  left join s2t_fhir.validation_run v on v.validation_run_id=x.validation_id
  left join lateral (
    select ce.*,count(*) over () as event_count
    from s2t_fhir.candidate_import_request_event ce
    where ce.candidate_import_request_id=x.request_id and ce.event_code='VALIDATION_COMPLETED'
    order by ce.sequence_number desc limit 1
  ) e on true
  cross join lateral (
    select count(*) filter (where s.value_code='CANDIDATE')=1
       and count(*) filter (where s.value_code='CANDIDATE' and b.baseline_version_id=x.new_id
             and le.baseline_lifecycle_event_id=r.published_candidate_lifecycle_event_id)=1 as candidate_exact,
       count(*) filter (where b.baseline_version_id=x.previous_id)=1
       and count(*) filter (where b.baseline_version_id=x.previous_id and s.value_code='SUPERSEDED')=1 as previous_exact,
       count(*) filter (where s.value_code='ACTIVE')=1
       and count(*) filter (where s.value_code='ACTIVE' and b.baseline_version_id=x.active_id
             and le.baseline_lifecycle_event_id=x.active_event)=1 as active_exact
    from s2t_fhir.baseline_version b
    join s2t_fhir.baseline_lifecycle_event le using(baseline_version_id)
    join s2t_fhir.reference_value s on s.reference_value_id=le.lifecycle_status_value_id
    where b.baseline_series_id=r.baseline_series_id
      and not exists (select 1 from s2t_fhir.baseline_lifecycle_event n
                      where n.supersedes_event_id=le.baseline_lifecycle_event_id)
  ) l
), evaluated as materialized (
  select f.*,case when request_published and candidate_current and receipt_matches
    then s2t_fhir._candidate_approval_provenance(new_id,candidate_event) end as provenance
  from facts f
)
select request_id,current_state,new_id as candidate_baseline_id,candidate_event as candidate_lifecycle_event_id,
       previous_id as previous_candidate_baseline_id,active_id as expected_active_baseline_id,
       active_event as expected_active_lifecycle_event_id,request_published,candidate_current,
       previous_superseded,active_unchanged,detail_schema_version,receipt->>'version' as receipt_version,
       registered_sha256,registered_byte_size,artifact_id,import_id,validation_id,artifact_manifest_reused,
       candidate_count,accepted_count,warning_count,error_count,quarantined_count,receipt_matches,
       coalesce((provenance->>'governedRowCount')::integer=293,false) as provenance_recognized,
       no_baseline_approval,no_passing_gate,no_promotion,
       case when request_published and candidate_current and previous_superseded and active_unchanged
         and receipt_matches and (provenance->>'governedRowCount')::integer=293
         and artifact_manifest_reused='true'::jsonb and candidate_count=293 and accepted_count=293
         and warning_count=0 and error_count=0 and quarantined_count=0
         and no_baseline_approval and no_passing_gate and no_promotion then 'PASS' else 'FAIL' end as result
from evaluated;
