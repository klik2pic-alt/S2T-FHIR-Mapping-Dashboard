-- Migration 031 read-only postdeploy verification.
with routines as (
  select p.oid,n.nspname schema_name,p.proname,p.provolatile,p.prosecdef,
         p.proconfig,pg_catalog.pg_get_userbyid(p.proowner) owner_name
  from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid=p.pronamespace
  where p.oid in (
    's2t_fhir._candidate_promotion_governance_state(uuid,uuid)'::regprocedure,
    's2t_fhir_api._get_candidate_promotion_readiness_legacy_031(text,uuid,uuid,uuid,uuid,timestamp with time zone)'::regprocedure,
    's2t_fhir_api.get_candidate_promotion_readiness(text,uuid,uuid,uuid,uuid,timestamp with time zone)'::regprocedure,
    's2t_fhir.validate_candidate_promotion_governance()'::regprocedure,
    's2t_fhir_api.get_candidate_promotion_confirmation(text,uuid,uuid,uuid,uuid)'::regprocedure,
    's2t_fhir_api.promote_candidate_baseline(uuid,uuid,uuid,uuid,uuid,uuid,timestamp with time zone,text)'::regprocedure)
), checks as (
  select 1 check_no,'six hardened routine definitions exact' check_name,
    count(*)=6 and bool_and(owner_name='s2t_fhir_owner' and prosecdef and proconfig is not distinct from array['search_path=""']) ok,
    pg_catalog.format('%s/6 metadata exact',count(*) filter(where owner_name='s2t_fhir_owner' and prosecdef and proconfig is not distinct from array['search_path=""'])) detail from routines
  union all select 2,'governance helper stable; mutation paths volatile',
    (select count(*)=1 from routines where proname='_candidate_promotion_governance_state' and provolatile='s')
    and (select count(*)=5 from routines where proname<>'_candidate_promotion_governance_state' and provolatile='v'),'expected volatility'
  union all select 3,'governance trigger exact',count(*)=1,pg_catalog.format('%s/1 exact',count(*))
    from pg_catalog.pg_trigger where tgrelid='s2t_fhir.baseline_activation_context'::regclass
    and tgname='baseline_activation_context_z_governance_trg' and not tgisinternal
    and tgfoid='s2t_fhir.validate_candidate_promotion_governance()'::regprocedure
  union all select 4,'existing activation integrity trigger preserved',count(*)=1,pg_catalog.format('%s/1 exact',count(*))
    from pg_catalog.pg_trigger where tgrelid='s2t_fhir.baseline_activation_context'::regclass
    and tgname='baseline_activation_context_integrity_trg' and not tgisinternal
    and tgfoid='s2t_fhir.validate_baseline_activation_context()'::regprocedure
  union all select 5,'governance requirement remains blocking',count(*)=1,pg_catalog.format('%s/1 exact',count(*))
    from s2t_fhir.release_gate_requirement r join s2t_fhir.release_gate_definition d using(release_gate_definition_id)
    where d.gate_code='BASELINE_IMPORT' and d.version_label='v1' and r.requirement_code='GOVERNANCE_APPROVED' and r.is_blocking
  union all select 6,'helper proves baseline-bound current approval',
    pg_catalog.pg_get_functiondef('s2t_fhir._candidate_promotion_governance_state(uuid,uuid)'::regprocedure) like '%item.baseline_version_id = p_baseline_version_id%'
    and pg_catalog.pg_get_functiondef('s2t_fhir._candidate_promotion_governance_state(uuid,uuid)'::regprocedure) like '%successor.supersedes_action_id = action.governance_action_id%'
    and pg_catalog.pg_get_functiondef('s2t_fhir._candidate_promotion_governance_state(uuid,uuid)'::regprocedure) like '%action_type.value_code = ''APPROVED''%', 'baseline/current/APPROVED predicates present'
  union all select 7,'confirmation returns exact optimistic identities',
    pg_catalog.pg_get_functiondef('s2t_fhir_api.get_candidate_promotion_confirmation(text,uuid,uuid,uuid,uuid)'::regprocedure) like all(array['%candidateBaselineVersionId%','%candidateLifecycleEventId%','%importRunId%','%releaseGateEvaluationId%','%activeBaselineVersionId%','%activeLifecycleEventId%']), 'six promote identities present'
  union all select 8,'confirmation returns review/governance/gate/readiness summaries',
    pg_catalog.pg_get_functiondef('s2t_fhir_api.get_candidate_promotion_confirmation(text,uuid,uuid,uuid,uuid)'::regprocedure) like all(array['%''review''%','%''governance''%','%''releaseGateRequirements''%','%''readiness''%']), 'four summary sections present'
  union all select 9,'confirmation excludes actor/principal fields',
    pg_catalog.pg_get_functiondef('s2t_fhir_api.get_candidate_promotion_confirmation(text,uuid,uuid,uuid,uuid)'::regprocedure) not like '%actorPrincipalId%'
    and pg_catalog.pg_get_functiondef('s2t_fhir_api.get_candidate_promotion_confirmation(text,uuid,uuid,uuid,uuid)'::regprocedure) not like '%initiatingHumanPrincipalId%', 'no spoofable authority fields'
  union all select 10,'stable PROMOTE SQLSTATEs present',
    pg_catalog.pg_get_functiondef('s2t_fhir_api.promote_candidate_baseline(uuid,uuid,uuid,uuid,uuid,uuid,timestamp with time zone,text)'::regprocedure) like all(array['%P3100%','%P3101%','%P3102%','%P3103%','%P3105%','%P3106%','%P3107%','%P3108%','%P3109%'])
    and pg_catalog.pg_get_functiondef('s2t_fhir.validate_candidate_promotion_governance()'::regprocedure) like '%P3104%', 'stable classifications installed'
  union all select 11,'private helper and trigger function not browser executable',
    not pg_catalog.has_function_privilege('authenticated','s2t_fhir._candidate_promotion_governance_state(uuid,uuid)','EXECUTE')
    and not pg_catalog.has_function_privilege('authenticated','s2t_fhir.validate_candidate_promotion_governance()','EXECUTE')
    and not pg_catalog.has_function_privilege('authenticated','s2t_fhir_api._get_candidate_promotion_readiness_legacy_031(text,uuid,uuid,uuid,uuid,timestamptz)','EXECUTE')
    and not pg_catalog.has_function_privilege('anon','s2t_fhir_api._get_candidate_promotion_readiness_legacy_031(text,uuid,uuid,uuid,uuid,timestamptz)','EXECUTE')
    and not pg_catalog.has_function_privilege('service_role','s2t_fhir_api._get_candidate_promotion_readiness_legacy_031(text,uuid,uuid,uuid,uuid,timestamptz)','EXECUTE')
    and not pg_catalog.has_function_privilege('anon','s2t_fhir._candidate_promotion_governance_state(uuid,uuid)','EXECUTE'),'private execute closed'
  union all select 12,'confirmation authenticated-only',
    pg_catalog.has_function_privilege('authenticated','s2t_fhir_api.get_candidate_promotion_confirmation(text,uuid,uuid,uuid,uuid)','EXECUTE')
    and not pg_catalog.has_function_privilege('anon','s2t_fhir_api.get_candidate_promotion_confirmation(text,uuid,uuid,uuid,uuid)','EXECUTE'),'authenticated=yes anon=no'
  union all select 13,'Promotion ACL remains narrow',
    pg_catalog.has_function_privilege('authenticated','s2t_fhir_api.promote_candidate_baseline(uuid,uuid,uuid,uuid,uuid,uuid,timestamp with time zone,text)','EXECUTE')
    and not pg_catalog.has_function_privilege('anon','s2t_fhir_api.promote_candidate_baseline(uuid,uuid,uuid,uuid,uuid,uuid,timestamp with time zone,text)','EXECUTE'),'authenticated=yes anon=no'
  union all select 14,'browser governance table DML remains absent',
    not pg_catalog.has_table_privilege('authenticated','s2t_fhir.governance_item','INSERT,UPDATE,DELETE')
    and not pg_catalog.has_table_privilege('authenticated','s2t_fhir.governance_action','INSERT,UPDATE,DELETE')
    and not pg_catalog.has_table_privilege('anon','s2t_fhir.governance_action','INSERT,UPDATE,DELETE'),'no browser governance DML'
  union all select 15,'no service-role Promotion authority introduced',
    not pg_catalog.has_function_privilege('service_role','s2t_fhir_api.get_candidate_promotion_confirmation(text,uuid,uuid,uuid,uuid)','EXECUTE')
    and not pg_catalog.has_function_privilege('service_role','s2t_fhir_api.promote_candidate_baseline(uuid,uuid,uuid,uuid,uuid,uuid,timestamp with time zone,text)','EXECUTE'),'service_role execute absent'
  union all select 16, 'retained PUBLISHED request and lifecycle identities exact',
    exists (select 1 from s2t_fhir.candidate_import_request
            where candidate_import_request_id='ef7d9ed5-08fa-46d8-90b8-44904e4ab2cd'
              and current_state='PUBLISHED'
              and baseline_version_id='02ae7fba-e819-4491-9fc8-b1f08a40e739'
              and published_candidate_lifecycle_event_id='f59bebb7-6135-4168-81b5-532575fabfd6')
    and (select count(*)=2
         from s2t_fhir.current_baseline_lifecycle_event e
         join s2t_fhir.reference_value v on v.reference_value_id=e.lifecycle_status_value_id
         where (e.baseline_version_id,e.baseline_lifecycle_event_id,v.value_code) in (
           ('02ae7fba-e819-4491-9fc8-b1f08a40e739','f59bebb7-6135-4168-81b5-532575fabfd6','CANDIDATE'),
           ('8d088953-0f9c-5795-a365-f4b41ba6a493','743e665a-f32c-5a1c-b84c-409ea42c8fa6','ACTIVE')))
    and not exists (select 1 from s2t_fhir.baseline_activation_context
                    where baseline_version_id='02ae7fba-e819-4491-9fc8-b1f08a40e739'),
    'compare the retained-state fingerprint with the other verifier output'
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
), summary as (
  select count(*) as total_checks,
         count(*) filter (where ok is true) as pass_count,
         count(*) filter (where ok is not true) as fail_count
  from checks
)
select c.check_no, c.check_name, case when c.ok then 'PASS' else 'FAIL' end as result,
       c.detail, s.total_checks, s.pass_count, s.fail_count,
       case when s.total_checks=16 and s.fail_count=0 then 'PASS' else 'FAIL' end as overall_result,
       r.retained_state_fingerprint
from checks c cross join summary s cross join retained r
order by c.check_no;
