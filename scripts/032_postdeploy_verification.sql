-- One read-only result set. Exact function OIDs avoid testing the wrong overload.
with ids as (
  select to_regprocedure('s2t_fhir_api._service_complete_candidate_import_validation(uuid,uuid,jsonb,jsonb,jsonb,bytea,bytea,bigint,uuid,uuid)') as completion,
         to_regprocedure('s2t_fhir_api.approve_candidate_for_promotion(uuid,uuid,text)') as approval,
         to_regprocedure('s2t_fhir_api.get_candidate_approval_state(uuid,uuid)') as lookup,
         to_regprocedure('s2t_fhir._candidate_approval_provenance(uuid,uuid)') as evaluator
), checks(check_name,passed) as (
  select x.* from ids i cross join lateral (values
    ('legacy completion signature retired',to_regprocedure('s2t_fhir_api._service_complete_candidate_import_validation(uuid,uuid,jsonb,jsonb,jsonb,bytea,uuid,uuid)') is null),
    ('trusted completion ACL',has_function_privilege('service_role',i.completion,'EXECUTE')
      and not has_function_privilege('authenticated',i.completion,'EXECUTE')
      and not has_function_privilege('anon',i.completion,'EXECUTE')),
    ('approval and read ACL',has_function_privilege('authenticated',i.approval,'EXECUTE')
      and has_function_privilege('authenticated',i.lookup,'EXECUTE')
      and not has_function_privilege('anon',i.approval,'EXECUTE')
      and not has_function_privilege('anon',i.lookup,'EXECUTE')
      and not has_function_privilege('service_role',i.approval,'EXECUTE')
      and not has_function_privilege('service_role',i.lookup,'EXECUTE')),
    ('private provenance evaluator',not has_function_privilege('authenticated',i.evaluator,'EXECUTE')
      and not has_function_privilege('anon',i.evaluator,'EXECUTE')
      and not has_function_privilege('service_role',i.evaluator,'EXECUTE')),
    ('definer metadata',4=(select count(*) from pg_proc p
      where p.oid in(i.completion,i.approval,i.lookup,i.evaluator)
        and p.prosecdef and pg_get_userbyid(p.proowner)='s2t_fhir_owner'
        and p.proconfig=array['search_path=""'])),
    ('independent capability allowed',exists(select 1 from pg_constraint c
       where c.conrelid='s2t_fhir.baseline_action_authorization'::regclass
       and c.conname='baseline_action_authorization_capability_ck' and c.convalidated
       and pg_get_constraintdef(c.oid) like '%S2T_BASELINE_APPROVE%'))
  ) x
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
