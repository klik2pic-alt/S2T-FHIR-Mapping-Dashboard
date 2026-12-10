-- Run against the target catalog before applying 032.
with checks(check_name,passed) as (values
 ('031 confirmation available',to_regprocedure('s2t_fhir_api.get_candidate_promotion_confirmation(text,uuid,uuid,uuid,uuid)') is not null),
 ('029 completion signature available',to_regprocedure('s2t_fhir_api._service_complete_candidate_import_validation(uuid,uuid,jsonb,jsonb,jsonb,bytea,uuid,uuid)') is not null),
 ('032 mutation absent',to_regprocedure('s2t_fhir_api.approve_candidate_for_promotion(uuid,uuid,text)') is null),
 ('baseline authorization check exists',exists(select 1 from pg_constraint where conrelid='s2t_fhir.baseline_action_authorization'::regclass
   and conname='baseline_action_authorization_capability_ck' and convalidated)),
 ('exact four blocking gate requirement codes',coalesce((
   select array_agg(r.requirement_code order by r.requirement_code)=array[
      'AUTHORITATIVE_ARTIFACT_REGISTERED','GOVERNANCE_APPROVED','PROVENANCE_RECONCILED','VALIDATION_COMPLETED']
     and bool_and(r.is_blocking)
   from s2t_fhir.release_gate_definition d join s2t_fhir.release_gate_requirement r using(release_gate_definition_id)
   where d.gate_code='BASELINE_IMPORT' and d.version_label='v1'),false)),
 ('no active validation lease',not exists(select 1 from s2t_fhir.candidate_import_request
   where current_state='VALIDATING' and validation_lease_expires_at>transaction_timestamp()))
), retained as (
  select md5(jsonb_build_array(
    (select to_jsonb(r) from s2t_fhir.candidate_import_request r
     where r.candidate_import_request_id='ef7d9ed5-08fa-46d8-90b8-44904e4ab2cd'),
    (select jsonb_agg(to_jsonb(e) order by e.baseline_lifecycle_event_id)
     from s2t_fhir.current_baseline_lifecycle_event e
     where e.baseline_version_id in ('02ae7fba-e819-4491-9fc8-b1f08a40e739','8d088953-0f9c-5795-a365-f4b41ba6a493')),
    (select jsonb_agg(to_jsonb(a) order by a.baseline_activation_context_id)
     from s2t_fhir.baseline_activation_context a
     where a.baseline_version_id in ('02ae7fba-e819-4491-9fc8-b1f08a40e739','8d088953-0f9c-5795-a365-f4b41ba6a493'))
  )::text) as retained_state_fingerprint
)
select check_name,case when passed then 'PASS' else 'FAIL' end as result,
       count(*) filter(where passed) over() as pass_count,count(*) over() as total,
       retained_state_fingerprint
from checks cross join retained;
