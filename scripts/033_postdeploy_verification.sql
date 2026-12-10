-- Read-only TEST snapshot. Compare metadata and retained-state fingerprints across 033.
with expected as (
  select '4f8541bd-05bc-4ff3-9911-8d5c6ed036fc'::uuid as request_id,
         '4fc4a479-c131-4fad-ba0b-207208958250'::uuid as candidate_id,
         '781741f8-d75a-4e5d-b6a4-acab0b8f2722'::uuid as candidate_event,
         '8d088953-0f9c-5795-a365-f4b41ba6a493'::uuid as active_id,
         '743e665a-f32c-5a1c-b84c-409ea42c8fa6'::uuid as active_event,
         pg_catalog.decode('d794d7a0d797d799d795d7aa20d7a0d795d7a1d7a4d795d7aa20d79ed7a2d795d793d79bd79f','hex') as sheet_utf8,
         pg_catalog.convert_from(pg_catalog.decode(
           'c397e2809dc397c2a0c397e28094c397e284a2c397e280a2c397c2aa20c397c2a0c397e280a2c397c2a1c397c2a4c397e280a2c397c2aa20c397c5bec397c2a2c397e280a2c397e2809cc397e280bac397c5b8',
           'hex'),'UTF8') as corrupted_sheet
), evaluator as (
  select f.oid, pg_catalog.pg_get_userbyid(f.proowner) as owner_name,
         f.proacl::text as acl, f.prosecdef, f.proconfig, f.provolatile, f.proparallel, f.proisstrict,
         pg_catalog.pg_get_function_identity_arguments(f.oid) as arguments,
         pg_catalog.md5(pg_catalog.replace(f.prosrc,E'\r\n',E'\n')) as body_md5,
         f.prosrc as body,
         coalesce(f.prokind='f' and f.prolang=(select oid from pg_catalog.pg_language where lanname='plpgsql')
           and f.prorettype='pg_catalog.jsonb'::regtype and not f.proretset
           and f.proargnames=array['p_baseline','p_event'] and f.pronargdefaults=0
           and pg_catalog.pg_get_userbyid(f.proowner)='s2t_fhir_owner'
           and f.prosecdef and f.proconfig=array['search_path=""'] and f.provolatile='v'
           and f.proparallel='u' and not f.proisstrict
           and not exists (
             select 1 from pg_catalog.aclexplode(coalesce(f.proacl,pg_catalog.acldefault('f',f.proowner))) a
             where a.grantee<>f.proowner or a.grantor<>f.proowner
           ) and not exists (
             select 1 from (values ('anon'),('authenticated'),('service_role'),
               ('s2t_fhir_importer'),('s2t_fhir_api_reader'),('s2t_fhir_governance_reader')) roles(role_name)
             where pg_catalog.has_function_privilege(roles.role_name,f.oid,'EXECUTE')
           ),false) as target_metadata_exact
  from (values (pg_catalog.to_regprocedure('s2t_fhir._candidate_approval_provenance(uuid,uuid)'))) target(oid)
  left join pg_catalog.pg_proc f on f.oid=target.oid
), leaves as (
  select l.baseline_version_id,l.baseline_lifecycle_event_id,s.value_code as status
  from expected x
  join s2t_fhir.baseline_version candidate on candidate.baseline_version_id=x.candidate_id
  join s2t_fhir.baseline_version b on b.baseline_series_id=candidate.baseline_series_id
  join s2t_fhir.current_baseline_lifecycle_event l on l.baseline_version_id=b.baseline_version_id
  join s2t_fhir.reference_value s on s.reference_value_id=l.lifecycle_status_value_id
  join s2t_fhir.reference_domain d on d.reference_domain_id=s.reference_domain_id
  where d.domain_code='BASELINE_LIFECYCLE_STATUS' and s.value_code in ('CANDIDATE','ACTIVE')
), state as (
  select x.*, snapshots.current_leaves,
         coalesce(r.current_state='PUBLISHED' and r.baseline_version_id=x.candidate_id
           and r.published_candidate_lifecycle_event_id=x.candidate_event,false) as request_exact,
         snapshots.current_leaves is not distinct from pg_catalog.jsonb_build_object(
           'CANDIDATE',pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_array(x.candidate_id,x.candidate_event)),
           'ACTIVE',pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_array(x.active_id,x.active_event))
         ) as current_identities_exact,
         not exists (
           select 1 from s2t_fhir.governance_item g
           join s2t_fhir.governance_action ga using(governance_item_id)
           join s2t_fhir.reference_value s on s.reference_value_id=ga.action_type_value_id
           where g.baseline_version_id=x.candidate_id and s.value_code='APPROVED'
         ) as no_approval,
         not exists (select 1 from s2t_fhir.release_gate_evaluation g where g.baseline_version_id=x.candidate_id) as no_gate,
         not exists (select 1 from s2t_fhir.baseline_activation_context a where a.baseline_version_id=x.candidate_id)
           and not exists (
             select 1 from s2t_fhir.baseline_lifecycle_event l
             join s2t_fhir.reference_value s on s.reference_value_id=l.lifecycle_status_value_id
             where l.baseline_version_id=x.candidate_id and s.value_code='ACTIVE'
           ) as no_promotion,
         pg_catalog.to_jsonb(r) as request_snapshot
  from expected x
  left join s2t_fhir.candidate_import_request r on r.candidate_import_request_id=x.request_id
  cross join lateral (
    select pg_catalog.jsonb_object_agg(t.status,t.identities) as current_leaves
    from (select status,pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_array(baseline_version_id,baseline_lifecycle_event_id)
            order by baseline_version_id,baseline_lifecycle_event_id) as identities
          from leaves group by status) t
  ) snapshots
), facts as (
  select e.oid,e.owner_name,e.acl,e.prosecdef,e.proconfig,e.provolatile,e.proparallel,e.proisstrict,e.arguments,
         e.body_md5,e.target_metadata_exact,
         pg_catalog.md5((pg_catalog.to_jsonb(e)-array['body','body_md5'])::text) as metadata_fingerprint,
         s.request_id,s.candidate_id,s.candidate_event,s.current_leaves,s.request_exact,
         s.current_identities_exact,s.no_approval,s.no_gate,s.no_promotion,
         pg_catalog.md5(pg_catalog.jsonb_build_array(s.request_snapshot,s.current_leaves,
           s.no_approval,s.no_gate,s.no_promotion)::text) as retained_state_fingerprint,
         coalesce(e.body_md5='1188f4dd4134dcb4c1f7cbf1570f8827',false) as expected_body,
         pg_catalog.convert_to(U&'\05D4\05E0\05D7\05D9\05D5\05EA \05E0\05D5\05E1\05E4\05D5\05EA \05DE\05E2\05D5\05D3\05DB\05DF','UTF8')=s.sheet_utf8 as unicode_bytes_exact,
         coalesce(length(e.body)-length(replace(e.body,$escape$U&'\05D4\05E0\05D7\05D9\05D5\05EA \05E0\05D5\05E1\05E4\05D5\05EA \05DE\05E2\05D5\05D3\05DB\05DF'$escape$,''))
           =2*length($escape$U&'\05D4\05E0\05D7\05D9\05D5\05EA \05E0\05D5\05E1\05E4\05D5\05EA \05DE\05E2\05D5\05D3\05DB\05DF'$escape$),false) as two_ascii_escaped_literals,
         coalesce(strpos(e.body,s.corrupted_sheet)=0,false) as no_corrupted_literal
  from evaluator e cross join state s
)
, checked as materialized (
  select facts.*, target_metadata_exact and request_exact and current_identities_exact
         and no_approval and no_gate and no_promotion and expected_body
    and unicode_bytes_exact and two_ascii_escaped_literals and no_corrupted_literal as ready_to_evaluate
  from facts
), evaluated as materialized (
  select checked.*, case when ready_to_evaluate
    then s2t_fhir._candidate_approval_provenance(candidate_id,candidate_event) end as provenance
  from checked
)
select evaluated.*, provenance->>'governedRowCount' as governed_row_count,
       case when ready_to_evaluate and provenance->'governedRowCount'='293'::jsonb
         and provenance->>'requestId'=request_id::text then 'PASS' else 'FAIL' end as result
from evaluated;
