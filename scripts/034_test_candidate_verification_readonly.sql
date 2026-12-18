-- TEST operator only. The principal below is the existing authorized reviewer.
-- The subject claim is transaction-local and never returned. The readers run
-- under browser roles. Private evidence reads use the governed owner role.
begin read only;
set local role s2t_fhir_owner;

do $read$
declare
  candidate constant uuid := '4fc4a479-c131-4fad-ba0b-207208958250';
  candidate_event constant uuid := '781741f8-d75a-4e5d-b6a4-acab0b8f2722';
  reviewer_subject text;
  doc jsonb;
  progress jsonb;
  active_doc jsonb;
begin
  select p.external_subject into strict reviewer_subject
  from s2t_fhir.principal p
  where p.principal_id = '196fdc64-e6b2-4e5d-9d12-4a214c81f79f'
    and p.external_issuer = 'supabase-auth' and p.disabled_at is null;
  perform pg_catalog.set_config('request.jwt.claim.sub',reviewer_subject,true);
  set local role authenticated;
  doc := s2t_fhir_api.get_candidate_medication_request_cato(candidate,candidate_event);
  progress := s2t_fhir_api.get_candidate_mapping_review_progress(candidate,candidate_event);
  set local role anon;
  active_doc := s2t_fhir_api.get_active_medication_request_cato();
  set local role s2t_fhir_owner;
  perform pg_catalog.set_config('s2t_fhir.test034_read_evidence',jsonb_build_object(
    'candidate',doc,'progress',progress,'active',active_doc)::text,true);
end
$read$;

with recursive expected as (
  select '4fc4a479-c131-4fad-ba0b-207208958250'::uuid as candidate_id,
         '781741f8-d75a-4e5d-b6a4-acab0b8f2722'::uuid as candidate_event,
         '8d088953-0f9c-5795-a365-f4b41ba6a493'::uuid as active_id,
         '743e665a-f32c-5a1c-b84c-409ea42c8fa6'::uuid as active_event,
         pg_catalog.current_setting('s2t_fhir.test034_read_evidence')::jsonb as evidence
), actual(node,section_id,parent_id) as (
  select root.node,section.value->>'id',null::text
  from expected x
  cross join lateral jsonb_array_elements(x.evidence#>'{candidate,sections}') section(value)
  cross join lateral jsonb_array_elements(section.value->'elements') root(node)
  union all
  select child.node,parent.section_id,parent.node->>'id'
  from actual parent
  cross join lateral jsonb_array_elements(coalesce(parent.node->'children','[]'::jsonb)) child(node)
), source as materialized (
  select n.* from expected x
  cross join lateral s2t_fhir_api._candidate_mapping_nodes(x.candidate_id,x.candidate_event) n
), reconciliation as (
  select count(*) filter (where a.node is not null) as mapping_nodes,
         count(distinct a.node->>'id') as distinct_nodes,
         count(*) filter (where a.node is not null and not (a.node ? 'profile')) as omitted_profiles,
         count(*) filter (where a.node is not null and a.node ? 'profile'
           and (a.node->>'profile' in ('IL CORE','HDP','LOCAL')) is not true) as invalid_profiles,
         count(*) filter (where a.node is null or n.node_id is null
           or (a.node - 'children') is distinct from n.payload
           or a.section_id is distinct from n.section_id
           or a.parent_id is distinct from parent.node_id) as identity_hierarchy_or_payload_mismatches
  from actual a full join source n on n.node_id=a.node->>'id'
  left join source parent on parent.mapping_key=n.parent_mapping_key
), facts as (
  select r.*, x.candidate_id, x.candidate_event, x.active_id, x.active_event,
         coalesce(b.version_label='TEST-M032-PROVENANCE-01'
           and x.evidence#>>'{candidate,baselineVersionId}'=x.candidate_id::text
           and x.evidence#>>'{candidate,candidateLifecycleEventId}'=x.candidate_event::text
           and exists (select 1 from s2t_fhir.current_baseline_lifecycle_event c
             join s2t_fhir.reference_value v on v.reference_value_id=c.lifecycle_status_value_id
             where c.baseline_version_id=x.candidate_id and c.baseline_lifecycle_event_id=x.candidate_event
               and v.value_code='CANDIDATE'),false) as candidate_current,
         jsonb_typeof(x.evidence->'active')='object' and exists (
           select 1 from s2t_fhir_api._active_release_context a
           join s2t_fhir.current_baseline_lifecycle_event c using (baseline_version_id)
           where a.source_system='CATO' and a.fhir_resource='MedicationRequest'
             and a.baseline_version_id=x.active_id and c.baseline_lifecycle_event_id=x.active_event
         ) as active_unchanged,
         pg_catalog.md5((x.evidence->'active')::text) as active_payload_fingerprint,
         coalesce((s2t_fhir._candidate_approval_provenance(x.candidate_id,x.candidate_event)->>'governedRowCount')::integer=293,false)
           as provenance_recognized,
         (x.evidence#>>'{progress,total}')::integer as review_total,
         (x.evidence#>>'{progress,reviewed}')::integer as reviewed
  from expected x cross join reconciliation r
  left join s2t_fhir.baseline_version b on b.baseline_version_id=x.candidate_id
)
select *, case when mapping_nodes=293 and distinct_nodes=293 and omitted_profiles=238
  and invalid_profiles=0 and identity_hierarchy_or_payload_mismatches=0
  and candidate_current and active_unchanged and provenance_recognized
  and review_total=293 and reviewed<review_total then 'PASS' else 'FAIL' end as result
from facts;

rollback;
