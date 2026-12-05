-- Migration 031 read-only preflight. No persistent writes or mutating calls.
with checks as (
  select 1 as check_no, 'owner role exists'::text as check_name,
    pg_catalog.to_regrole('s2t_fhir_owner') is not null as ok,
    coalesce(pg_catalog.to_regrole('s2t_fhir_owner')::text,'missing') as detail
  union all
  select 2, 'Promotion RPC exact signature exists',
    pg_catalog.to_regprocedure('s2t_fhir_api.promote_candidate_baseline(uuid,uuid,uuid,uuid,uuid,uuid,timestamp with time zone,text)') is not null,
    coalesce(pg_catalog.to_regprocedure('s2t_fhir_api.promote_candidate_baseline(uuid,uuid,uuid,uuid,uuid,uuid,timestamp with time zone,text)')::text,'missing')
  union all
  select 3, 'readiness RPC exact signature exists',
    pg_catalog.to_regprocedure('s2t_fhir_api.get_candidate_promotion_readiness(text,uuid,uuid,uuid,uuid,timestamp with time zone)') is not null,
    coalesce(pg_catalog.to_regprocedure('s2t_fhir_api.get_candidate_promotion_readiness(text,uuid,uuid,uuid,uuid,timestamp with time zone)')::text,'missing')
  union all
  select 4, 'activation integrity trigger exact', count(*)=1,
    pg_catalog.format('%s trigger(s)',count(*))
  from pg_catalog.pg_trigger t
  where t.tgrelid='s2t_fhir.baseline_activation_context'::regclass
    and t.tgname='baseline_activation_context_integrity_trg' and not t.tgisinternal
    and t.tgfoid='s2t_fhir.validate_baseline_activation_context()'::regprocedure
  union all
  select 5, 'blocking governance gate requirement exists', count(*)=1,
    pg_catalog.format('%s exact requirement(s)',count(*))
  from s2t_fhir.release_gate_requirement r
  join s2t_fhir.release_gate_definition d using(release_gate_definition_id)
  where d.gate_code='BASELINE_IMPORT' and d.version_label='v1'
    and r.requirement_code='GOVERNANCE_APPROVED' and r.is_blocking
  union all
  select 6, 'governance reference domains exact', count(*)=2,
    pg_catalog.format('%s/2 domains',count(*))
  from s2t_fhir.reference_domain
  where domain_code in ('GOVERNANCE_ACTION_TYPE','REQUIREMENT_OUTCOME')
  union all
  select 7, 'approval and passed values exact', count(*)=2,
    pg_catalog.format('%s/2 values',count(*))
  from s2t_fhir.reference_value v join s2t_fhir.reference_domain d using(reference_domain_id)
  where (d.domain_code,v.value_code) in (('GOVERNANCE_ACTION_TYPE','APPROVED'),('REQUIREMENT_OUTCOME','PASSED'))
  union all
  select 8, 'governance tables append-only protected', count(*)=2,
    pg_catalog.format('%s/2 protection triggers',count(*))
  from pg_catalog.pg_trigger t
  where t.tgrelid in ('s2t_fhir.governance_item'::regclass,'s2t_fhir.governance_action'::regclass)
    and t.tgname in ('governance_item_append_only_trg','governance_action_append_only_trg')
    and t.tgfoid='s2t_fhir.reject_append_only_change()'::regprocedure
    and not t.tgisinternal
  union all
  select 9, 'browser roles lack governance table writes',
    not pg_catalog.has_table_privilege('authenticated','s2t_fhir.governance_item','INSERT,UPDATE,DELETE')
    and not pg_catalog.has_table_privilege('authenticated','s2t_fhir.governance_action','INSERT,UPDATE,DELETE')
    and not pg_catalog.has_table_privilege('anon','s2t_fhir.governance_item','INSERT,UPDATE,DELETE')
    and not pg_catalog.has_table_privilege('anon','s2t_fhir.governance_action','INSERT,UPDATE,DELETE'),
    'anon/authenticated governance DML absent'
  union all
  select 10, 'Migration 031 objects absent',
    pg_catalog.to_regprocedure('s2t_fhir._candidate_promotion_governance_state(uuid,uuid)') is null
    and pg_catalog.to_regprocedure('s2t_fhir_api.get_candidate_promotion_confirmation(text,uuid,uuid,uuid,uuid)') is null,
    'new helper and public confirmation RPC must not pre-exist'
  union all
  select 11, 'retained PUBLISHED request and lifecycle identities exact',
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
  union all
  select 12, 'Promotion RPC ACL remains authenticated-only browser access',
    pg_catalog.has_function_privilege('authenticated','s2t_fhir_api.promote_candidate_baseline(uuid,uuid,uuid,uuid,uuid,uuid,timestamp with time zone,text)','EXECUTE')
    and not pg_catalog.has_function_privilege('anon','s2t_fhir_api.promote_candidate_baseline(uuid,uuid,uuid,uuid,uuid,uuid,timestamp with time zone,text)','EXECUTE'),
    'authenticated=execute anon=none'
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
       case when s.total_checks=12 and s.fail_count=0 then 'PASS' else 'FAIL' end as overall_result,
       r.retained_state_fingerprint
from checks c cross join summary s cross join retained r
order by c.check_no;
