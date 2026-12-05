-- Migration 031 rollback-only runtime acceptance on synthetic C03/C05 fixtures.
-- The retained F4C.9A request and versions are read-only fingerprint inputs.

-- Run the whole file in one fresh TEST session using an admin role that can
-- SET ROLE to s2t_fhir_owner and authenticated. Only the final SELECT emits rows.
begin isolation level read committed;
set local role s2t_fhir_owner;
set local timezone to 'UTC';

do $initialize$
begin
  -- SQL prepared statements are session-local and survive transaction rollback.
  -- Remove only this harness's old verdict before opening another test run.
  if exists (select 1 from pg_catalog.pg_prepared_statements where name='test_031_passed') then
    deallocate test_031_passed;
  end if;
  if exists (select 1 from pg_catalog.pg_prepared_statements where name='test_031_snapshot') then
    deallocate test_031_snapshot;
  end if;
end
$initialize$;

prepare test_031_snapshot as
with anchors(id) as (values
  ('023c0301-0000-4000-8000-000000000001'::uuid),
  ('023c0501-0000-4000-8000-000000000001'::uuid),
  ('023c0511-0000-4000-8000-000000000001'::uuid)
), synthetic_series(id) as (
  select distinct baseline_series_id from s2t_fhir.baseline_version where baseline_version_id in (select id from anchors)
), synthetic(id) as (
  select baseline_version_id from s2t_fhir.baseline_version where baseline_series_id in (select id from synthetic_series)
), retained(id, event_id, status) as (values
  ('02ae7fba-e819-4491-9fc8-b1f08a40e739'::uuid,'f59bebb7-6135-4168-81b5-532575fabfd6'::uuid,'CANDIDATE'),
  ('8d088953-0f9c-5795-a365-f4b41ba6a493'::uuid,'743e665a-f32c-5a1c-b84c-409ea42c8fa6'::uuid,'ACTIVE')
), scoped(id) as (
  select id from synthetic union select id from retained
), retained_request as (
  select * from s2t_fhir.candidate_import_request
  where candidate_import_request_id='ef7d9ed5-08fa-46d8-90b8-44904e4ab2cd'
), evidence(kind, row_data) as (
  select 'series', to_jsonb(t) from s2t_fhir.baseline_series t where baseline_series_id in (select id from synthetic_series)
  union all select 'baseline', to_jsonb(t) from s2t_fhir.baseline_version t where baseline_version_id in (select id from scoped)
  union all select 'baseline_artifact', to_jsonb(t) from s2t_fhir.baseline_artifact t where baseline_version_id in (select id from scoped)
  union all select 'import', to_jsonb(t) from s2t_fhir.import_run t where baseline_version_id in (select id from scoped)
  union all select 'validation', to_jsonb(t) from s2t_fhir.validation_run t
    join s2t_fhir.import_run i using(import_run_id) where i.baseline_version_id in (select id from scoped)
  union all select 'mapping', to_jsonb(t) from s2t_fhir.mapping_record t where baseline_version_id in (select id from scoped)
  union all select 'publication', to_jsonb(t) from s2t_fhir.baseline_candidate_context t where baseline_version_id in (select id from scoped)
  union all select 'lifecycle', to_jsonb(t) from s2t_fhir.baseline_lifecycle_event t where baseline_version_id in (select id from scoped)
  union all select 'current_leaf', to_jsonb(t) from s2t_fhir.current_baseline_lifecycle_event t where baseline_version_id in (select id from scoped)
  union all select 'activation', to_jsonb(t) from s2t_fhir.baseline_activation_context t
    where baseline_version_id in (select id from scoped) or prior_active_baseline_version_id in (select id from scoped)
  union all select 'relationship', to_jsonb(t) from s2t_fhir.baseline_relationship t
    where from_baseline_version_id in (select id from scoped) or to_baseline_version_id in (select id from scoped)
  union all select 'review_session', to_jsonb(t) from s2t_fhir.review_session t where baseline_version_id in (select id from scoped)
  union all select 'review_event', to_jsonb(t) from s2t_fhir.mapping_review_event t where baseline_version_id in (select id from scoped)
  union all select 'governance_item', to_jsonb(t) from s2t_fhir.governance_item t where baseline_version_id in (select id from scoped)
  union all select 'governance_action', to_jsonb(t) from s2t_fhir.governance_action t join s2t_fhir.governance_item i using(governance_item_id)
    where i.baseline_version_id in (select id from scoped)
  union all select 'gate', to_jsonb(t) from s2t_fhir.release_gate_evaluation t where baseline_version_id in (select id from scoped)
  union all select 'gate_result', to_jsonb(t) from s2t_fhir.release_gate_result t join s2t_fhir.release_gate_evaluation g using(release_gate_evaluation_id)
    where g.baseline_version_id in (select id from scoped)
  union all select 'request', to_jsonb(t) from retained_request t
  union all select 'request_event', to_jsonb(t) from s2t_fhir.candidate_import_request_event t
    join retained_request r using(candidate_import_request_id)
)
select coalesce(jsonb_agg(jsonb_build_array(kind,row_data) order by kind,row_data),'[]'::jsonb) as snapshot,
       (select count(*)=3 from synthetic where id in (select id from anchors))
       and (select count(*)=2 from synthetic_series)
       and (select count(*)=2 from retained r
            join s2t_fhir.current_baseline_lifecycle_event e
              on e.baseline_version_id=r.id and e.baseline_lifecycle_event_id=r.event_id
            join s2t_fhir.reference_value v on v.reference_value_id=e.lifecycle_status_value_id
            where v.value_code=r.status)
       and exists (select 1 from retained_request r join retained c on c.status='CANDIDATE'
                   where r.current_state='PUBLISHED' and r.baseline_version_id=c.id
                     and r.published_candidate_lifecycle_event_id=c.event_id)
       and not exists (select 1 from synthetic join retained using(id)) as scope_exact
from evidence;

do $capture_before$
declare
  v_snapshot jsonb;
  v_scope_exact boolean;
begin
  execute 'execute test_031_snapshot' into strict v_snapshot,v_scope_exact;
  if v_scope_exact is distinct from true then
    raise exception using errcode='55000', message='031 runtime prerequisite: synthetic or retained identities drifted';
  end if;
  perform pg_catalog.set_config('s2t_fhir.test031_before',v_snapshot::text,true);
end
$capture_before$;

set constraints all deferred;

create temp table pg_temp.test_031_results(
  test_no integer primary key,test_name text not null,result text not null,detail text
) on commit drop;
grant insert,select on pg_temp.test_031_results to authenticated;

do $prerequisite$
begin
  if not exists(select 1 from s2t_fhir.baseline_candidate_context where baseline_version_id='023c0511-0000-4000-8000-000000000001')
     or not exists(select 1 from s2t_fhir.release_gate_evaluation where release_gate_evaluation_id='023c0519-0000-4000-8000-000000000001')
     or exists(select 1 from s2t_fhir.baseline_activation_context where baseline_version_id='023c0511-0000-4000-8000-000000000001')
     or exists(select 1 from s2t_fhir.governance_item where item_code in
                 ('T031-RUNTIME-GOVERNANCE','T031-RUNTIME-GOVERNANCE-NEGATIVE'))
     or exists(select 1 from s2t_fhir.release_gate_evaluation where release_gate_evaluation_id in
                 ('03100000-0000-4000-8000-000000000003','03100000-0000-4000-8000-000000000011')) then
    raise exception '031 runtime prerequisite: retained C05 ready Candidate is absent, drifted, or already activated' using errcode='55000';
  end if;
end
$prerequisite$;

-- Prove the legacy passing gate without a linked approval cannot activate.
do $governance_negative$
declare v_event uuid; v_active_event uuid; v_state text;
begin
  perform pg_catalog.set_config('request.jwt.claim.sub','023c05a1-0000-4000-8000-000000000001',true);
  select candidate_lifecycle_event_id into strict v_event
  from s2t_fhir.baseline_candidate_context where baseline_version_id='023c0511-0000-4000-8000-000000000001';
  select baseline_lifecycle_event_id into strict v_active_event
  from s2t_fhir.current_baseline_lifecycle_event where baseline_version_id='023c0501-0000-4000-8000-000000000001';
  begin
    set local role authenticated;
    perform s2t_fhir_api.promote_candidate_baseline(
      '023c0511-0000-4000-8000-000000000001',v_event,'023c0513-0000-4000-8000-000000000001',
      '023c0519-0000-4000-8000-000000000001','023c0501-0000-4000-8000-000000000001',
      v_active_event,pg_catalog.transaction_timestamp(),'governance test');
    set local role s2t_fhir_owner;
  exception when others then get stacked diagnostics v_state=returned_sqlstate;
  end;
  insert into pg_temp.test_031_results values
    (5,'missing governance blocks promotion',case when v_state='P3104' then 'PASS' else 'FAIL' end,v_state);
end
$governance_negative$;

-- Rollback-local authoritative approval and successor gate.
insert into s2t_fhir.governance_item(
  governance_item_id,baseline_version_id,item_code,classification_value_id,title,description,created_by_principal_id)
select '03100000-0000-4000-8000-000000000001','023c0511-0000-4000-8000-000000000001',
       'T031-RUNTIME-GOVERNANCE',seed.classification_value_id,
       'T031 runtime approval','rollback-only Promotion governance proof','023c05a0-0000-4000-8000-000000000001'
from (select v.reference_value_id as classification_value_id
      from s2t_fhir.reference_value v join s2t_fhir.reference_domain d using(reference_domain_id)
      where d.domain_code='GOVERNANCE_CLASSIFICATION' and v.value_code='GOVERNANCE_DECISION') seed;

insert into s2t_fhir.governance_action(
  governance_action_id,governance_item_id,action_type_value_id,occurred_at,
  actor_principal_id,initiating_human_principal_id,rationale)
select '03100000-0000-4000-8000-000000000002','03100000-0000-4000-8000-000000000001',
       value.reference_value_id,pg_catalog.transaction_timestamp()-interval '1 microsecond',
       '023c05a0-0000-4000-8000-000000000001','023c05a0-0000-4000-8000-000000000001',
       'rollback-only explicit approval'
from s2t_fhir.reference_value value join s2t_fhir.reference_domain domain using(reference_domain_id)
where domain.domain_code='GOVERNANCE_ACTION_TYPE' and value.value_code='APPROVED';

insert into s2t_fhir.release_gate_evaluation(
  release_gate_evaluation_id,baseline_version_id,release_gate_definition_id,artifact_id,
  artifact_digest,validation_ruleset_id,validation_run_id,gate_outcome_value_id,
  evaluated_at,actor_principal_id,initiating_human_principal_id,supersedes_evaluation_id,
  governance_action_id,summary)
select '03100000-0000-4000-8000-000000000003',baseline_version_id,
       release_gate_definition_id,artifact_id,artifact_digest,validation_ruleset_id,
       validation_run_id,gate_outcome_value_id,pg_catalog.transaction_timestamp(),
       actor_principal_id,initiating_human_principal_id,release_gate_evaluation_id,
       '03100000-0000-4000-8000-000000000002','T031 rollback-only governed PASSED gate'
from s2t_fhir.release_gate_evaluation
where release_gate_evaluation_id='023c0519-0000-4000-8000-000000000001';

insert into s2t_fhir.release_gate_result(
  release_gate_result_id,release_gate_evaluation_id,release_gate_requirement_id,
  requirement_outcome_value_id,governance_action_id,evidence_json,explanation)
select pg_catalog.gen_random_uuid(),'03100000-0000-4000-8000-000000000003',
       requirement.release_gate_requirement_id,outcome.reference_value_id,
       case when requirement.requirement_code='GOVERNANCE_APPROVED'
         then '03100000-0000-4000-8000-000000000002'::uuid end,
       pg_catalog.jsonb_build_object('fixture','T031-ROLLBACK','requirement',requirement.requirement_code),
       'T031 rollback-only '||requirement.requirement_code
from s2t_fhir.release_gate_requirement requirement
join s2t_fhir.release_gate_definition definition using(release_gate_definition_id)
join s2t_fhir.reference_value outcome on outcome.value_code='PASSED'
join s2t_fhir.reference_domain outcome_domain on outcome_domain.reference_domain_id=outcome.reference_domain_id and outcome_domain.domain_code='REQUIREMENT_OUTCOME'
where definition.gate_code='BASELINE_IMPORT' and definition.version_label='v1';

insert into pg_temp.test_031_results
select 2,'governance approval exact and current',case when state#>>'{complete}'='true' then 'PASS' else 'FAIL' end,state::text
from (select s2t_fhir._candidate_promotion_governance_state('023c0511-0000-4000-8000-000000000001','03100000-0000-4000-8000-000000000003') state) q;

set local role authenticated;

insert into pg_temp.test_031_results
select 1,'fully ready Candidate confirmation',case when result#>>'{readiness,ready}'='true' then 'PASS' else 'FAIL' end,result::text
from (select s2t_fhir_api.get_candidate_promotion_confirmation('t023-conc-pack-20261009-r1-c05-resource') result) q;

insert into pg_temp.test_031_results
select 3,'confirmation exact Candidate and ACTIVE identities',case when
  result#>>'{candidate,baselineVersionId}'='023c0511-0000-4000-8000-000000000001'
  and result#>>'{active,baselineVersionId}'='023c0501-0000-4000-8000-000000000001'
  and result#>>'{candidate,lifecycleEventId}'=result#>>'{expected,candidateLifecycleEventId}'
  and result#>>'{active,lifecycleEventId}'=result#>>'{expected,activeLifecycleEventId}'
  and result#>>'{expected,importRunId}'='023c0513-0000-4000-8000-000000000001'
  and result#>>'{expected,releaseGateEvaluationId}'='03100000-0000-4000-8000-000000000003'
  and result#>>'{readiness,canPromoteCandidate}'='true'
  and result#>'{readiness,blockers}'='[]'::jsonb
  and result::text !~* '"[^"]*(principal|actor|token|secret)[^"]*"\s*:'
  then 'PASS' else 'FAIL' end,result::text
from (select s2t_fhir_api.get_candidate_promotion_confirmation('t023-conc-pack-20261009-r1-c05-resource') result) q;

insert into pg_temp.test_031_results
select 4,'confirmation review summary',case when (result#>>'{review,total}')::int>0
  and result#>>'{review,total}'=result#>>'{review,completed}'
  and result#>>'{review,hasOpenSession}'='false' then 'PASS' else 'FAIL' end,result::text
from (select s2t_fhir_api.get_candidate_promotion_confirmation('t023-conc-pack-20261009-r1-c05-resource') result) q;


set local role s2t_fhir_owner;

do $negative$
declare v_state text; v_event uuid; v_active_event uuid;
begin
  select candidate_lifecycle_event_id into strict v_event
  from s2t_fhir.baseline_candidate_context where baseline_version_id='023c0511-0000-4000-8000-000000000001';
  select baseline_lifecycle_event_id into strict v_active_event
  from s2t_fhir.current_baseline_lifecycle_event where baseline_version_id='023c0501-0000-4000-8000-000000000001';
  begin
    set local role authenticated;
    perform s2t_fhir_api.promote_candidate_baseline('03100000-0000-4000-8000-000000000099','03100000-0000-4000-8000-000000000098',
      '03100000-0000-4000-8000-000000000097','03100000-0000-4000-8000-000000000096',
      '023c0501-0000-4000-8000-000000000001','03100000-0000-4000-8000-000000000095',pg_catalog.transaction_timestamp(),'stale test');
    set local role s2t_fhir_owner;
  exception when others then get stacked diagnostics v_state=returned_sqlstate; end;
  insert into pg_temp.test_031_results values(6,'Candidate identity stale blocks promotion',case when v_state='P3101' then 'PASS' else 'FAIL' end,v_state);

  v_state:=null;
  begin
    set local role authenticated;
    perform s2t_fhir_api.promote_candidate_baseline('023c0511-0000-4000-8000-000000000001',
      v_event,
      '023c0513-0000-4000-8000-000000000001','03100000-0000-4000-8000-000000000003',
      '03100000-0000-4000-8000-000000000094','03100000-0000-4000-8000-000000000093',pg_catalog.transaction_timestamp(),'stale active');
    set local role s2t_fhir_owner;
  exception when others then get stacked diagnostics v_state=returned_sqlstate; end;
  insert into pg_temp.test_031_results values(7,'ACTIVE identity stale blocks promotion',case when v_state='P3102' then 'PASS' else 'FAIL' end,v_state);

  v_state:=null;
  begin
    set local role authenticated;
    perform s2t_fhir_api.promote_candidate_baseline('023c0511-0000-4000-8000-000000000001',
      v_event,
      '023c0513-0000-4000-8000-000000000001','03100000-0000-4000-8000-000000000003',
      '023c0501-0000-4000-8000-000000000001',v_active_event,
      pg_catalog.transaction_timestamp()+interval '1 hour','future');
    set local role s2t_fhir_owner;
  exception when others then get stacked diagnostics v_state=returned_sqlstate; end;
  insert into pg_temp.test_031_results values(8,'effective time invalid blocks promotion',case when v_state='P3106' then 'PASS' else 'FAIL' end,v_state);

  v_state:=null;
  begin
    set local role authenticated;
    perform s2t_fhir_api.promote_candidate_baseline('023c0511-0000-4000-8000-000000000001',
      v_event,
      '023c0513-0000-4000-8000-000000000001','03100000-0000-4000-8000-000000000003',
      '023c0501-0000-4000-8000-000000000001',v_active_event,
      pg_catalog.transaction_timestamp(),'   ');
    set local role s2t_fhir_owner;
  exception when others then get stacked diagnostics v_state=returned_sqlstate; end;
  insert into pg_temp.test_031_results values(9,'blank supersession reason blocked',case when v_state='P3100' then 'PASS' else 'FAIL' end,v_state);
end
$negative$;

do $review_negative$
declare v_event uuid;v_active_event uuid;v_session uuid;v_state text;v_node text;
begin
  select candidate_lifecycle_event_id into strict v_event from s2t_fhir.baseline_candidate_context where baseline_version_id='023c0511-0000-4000-8000-000000000001';
  select baseline_lifecycle_event_id into strict v_active_event from s2t_fhir.current_baseline_lifecycle_event where baseline_version_id='023c0501-0000-4000-8000-000000000001';
  v_node:='map-v1-'||pg_catalog.md5('T023-CONC-PACK-20261009-R1-C05-V2-node-1')||pg_catalog.md5('T023-CONC-PACK-20261009-R1-C05-V2-node-2');

  begin
    set local role authenticated;
    v_session:=s2t_fhir_api.start_authenticated_candidate_review_session('023c0511-0000-4000-8000-000000000001',v_event,'T031-REVIEW-INCOMPLETE','rollback-only');
    perform s2t_fhir_api.mark_authenticated_candidate_mapping_needs_follow_up('023c0511-0000-4000-8000-000000000001',v_event,v_node,v_session,'rollback-only incomplete');
    perform s2t_fhir_api.end_authenticated_candidate_review_session('023c0511-0000-4000-8000-000000000001',v_event,v_session);
    begin
      set local role authenticated;
      perform s2t_fhir_api.promote_candidate_baseline('023c0511-0000-4000-8000-000000000001',v_event,'023c0513-0000-4000-8000-000000000001','03100000-0000-4000-8000-000000000003','023c0501-0000-4000-8000-000000000001',v_active_event,pg_catalog.transaction_timestamp(),'review incomplete');
      set local role s2t_fhir_owner;
    exception when others then get stacked diagnostics v_state=returned_sqlstate; end;
    if v_state is distinct from 'P3103' then raise exception 'unexpected review classification %',v_state; end if;
    raise exception using errcode='P3999',message='rollback review branch';
  exception when sqlstate 'P3999' then
    insert into pg_temp.test_031_results values(10,'review incomplete blocks promotion','PASS','P3103');
  end;

  v_state:=null;
  begin
    set local role authenticated;
    v_session:=s2t_fhir_api.start_authenticated_candidate_review_session('023c0511-0000-4000-8000-000000000001',v_event,'T031-OPEN-SESSION','rollback-only');
    begin
      set local role authenticated;
      perform s2t_fhir_api.promote_candidate_baseline('023c0511-0000-4000-8000-000000000001',v_event,'023c0513-0000-4000-8000-000000000001','03100000-0000-4000-8000-000000000003','023c0501-0000-4000-8000-000000000001',v_active_event,pg_catalog.transaction_timestamp(),'open session');
      set local role s2t_fhir_owner;
    exception when others then get stacked diagnostics v_state=returned_sqlstate; end;
    if v_state is distinct from 'P3103' then raise exception 'unexpected open-session classification %',v_state; end if;
    raise exception using errcode='P3999',message='rollback open branch';
  exception when sqlstate 'P3999' then
    insert into pg_temp.test_031_results values(11,'open review session blocks promotion','PASS','P3103');
  end;
end
$review_negative$;

do $gate_negative$
declare v_event uuid;v_active_event uuid;v_c03_event uuid;v_state text;
begin
  select candidate_lifecycle_event_id into strict v_event from s2t_fhir.baseline_candidate_context where baseline_version_id='023c0511-0000-4000-8000-000000000001';
  select baseline_lifecycle_event_id into strict v_active_event from s2t_fhir.current_baseline_lifecycle_event where baseline_version_id='023c0501-0000-4000-8000-000000000001';
  if exists (select 1 from s2t_fhir.current_release_gate_evaluation
             where baseline_version_id='023c0301-0000-4000-8000-000000000001') then
    raise exception '031 runtime prerequisite: C03 missing-gate fixture has a gate';
  end if;
  select candidate_lifecycle_event_id into strict v_c03_event
  from s2t_fhir.baseline_candidate_context where baseline_version_id='023c0301-0000-4000-8000-000000000001';
  begin
    set local role authenticated;
    perform s2t_fhir_api.promote_candidate_baseline('023c0301-0000-4000-8000-000000000001',
      v_c03_event,
      '023c0303-0000-4000-8000-000000000001',null,null,null,
      pg_catalog.transaction_timestamp(),null);
    set local role s2t_fhir_owner;
  exception when others then get stacked diagnostics v_state=returned_sqlstate;
  end;
  insert into pg_temp.test_031_results values
    (12,'missing release gate blocks promotion',case when v_state='P3105' then 'PASS' else 'FAIL' end,v_state);

  v_state:=null;
  begin
    insert into s2t_fhir.release_gate_evaluation(release_gate_evaluation_id,baseline_version_id,release_gate_definition_id,artifact_id,artifact_digest,validation_ruleset_id,validation_run_id,gate_outcome_value_id,evaluated_at,actor_principal_id,initiating_human_principal_id,supersedes_evaluation_id,summary)
    select '03100000-0000-4000-8000-000000000011',gate.baseline_version_id,gate.release_gate_definition_id,gate.artifact_id,gate.artifact_digest,gate.validation_ruleset_id,gate.validation_run_id,outcome.reference_value_id,pg_catalog.transaction_timestamp(),gate.actor_principal_id,gate.initiating_human_principal_id,gate.release_gate_evaluation_id,'failed gate test'
    from s2t_fhir.release_gate_evaluation gate join s2t_fhir.reference_value outcome on outcome.value_code='FAILED' join s2t_fhir.reference_domain domain on domain.reference_domain_id=outcome.reference_domain_id and domain.domain_code='RELEASE_GATE_OUTCOME'
    where gate.release_gate_evaluation_id='03100000-0000-4000-8000-000000000003';
    begin
      set local role authenticated;
      perform s2t_fhir_api.promote_candidate_baseline('023c0511-0000-4000-8000-000000000001',v_event,'023c0513-0000-4000-8000-000000000001','03100000-0000-4000-8000-000000000011','023c0501-0000-4000-8000-000000000001',v_active_event,pg_catalog.transaction_timestamp(),'failed gate');
      set local role s2t_fhir_owner;
    exception when others then get stacked diagnostics v_state=returned_sqlstate; end;
    if v_state is distinct from 'P3105' then raise exception 'unexpected failed-gate classification %',v_state; end if;
    raise exception using errcode='P3999',message='rollback failed gate';
  exception when sqlstate 'P3999' then
    insert into pg_temp.test_031_results values(13,'release gate failed blocks promotion','PASS','P3105');
  end;
end
$gate_negative$;

do $capability_negative$
declare v_state text; v_event uuid; v_active_event uuid;
begin
  select candidate_lifecycle_event_id into strict v_event
  from s2t_fhir.baseline_candidate_context where baseline_version_id='023c0511-0000-4000-8000-000000000001';
  select baseline_lifecycle_event_id into strict v_active_event
  from s2t_fhir.current_baseline_lifecycle_event where baseline_version_id='023c0501-0000-4000-8000-000000000001';
  perform pg_catalog.set_config('request.jwt.claim.sub','023c03a1-0000-4000-8000-000000000001',true);
  begin
    set local role authenticated;
    perform s2t_fhir_api.promote_candidate_baseline('023c0511-0000-4000-8000-000000000001',
      v_event,
      '023c0513-0000-4000-8000-000000000001','03100000-0000-4000-8000-000000000003',
      '023c0501-0000-4000-8000-000000000001',v_active_event,
      pg_catalog.transaction_timestamp(),'capability test');
    set local role s2t_fhir_owner;
  exception when others then get stacked diagnostics v_state=returned_sqlstate; end;
  perform pg_catalog.set_config('request.jwt.claim.sub','023c05a1-0000-4000-8000-000000000001',true);
  insert into pg_temp.test_031_results values(21,'capability missing blocks promotion',case when v_state='P3109' then 'PASS' else 'FAIL' end,v_state);
end
$capability_negative$;

-- Each counterexample appends evidence inside its own subtransaction.
-- The sentinel rolls that evidence back before the next case.
do $governance_variants$
declare
  v_case record;
  v_candidate constant uuid := '023c0511-0000-4000-8000-000000000001';
  v_active constant uuid := '023c0501-0000-4000-8000-000000000001';
  v_original_gate constant uuid := '03100000-0000-4000-8000-000000000003';
  v_original_item constant uuid := '03100000-0000-4000-8000-000000000001';
  v_original_approval constant uuid := '03100000-0000-4000-8000-000000000002';
  v_context s2t_fhir.baseline_candidate_context%rowtype;
  v_active_event uuid;
  v_item uuid;
  v_action uuid;
  v_gate uuid;
  v_state text;
begin
  select * into strict v_context from s2t_fhir.baseline_candidate_context
  where baseline_version_id=v_candidate;
  select baseline_lifecycle_event_id into strict v_active_event
  from s2t_fhir.current_baseline_lifecycle_event where baseline_version_id=v_active;

  for v_case in select * from (values
    (22,'approval belongs to another baseline','APPROVED',true,false),
    (23,'linked approval has been superseded','REJECTED',false,true),
    (24,'linked action is not APPROVED','PROPOSED',true,false),
    (25,'governance item has ambiguous current actions','APPROVED',false,false)
  ) cases(test_no,test_name,action_type,use_new_gate,supersede)
  loop
    v_state := null;
    begin
      v_item := v_original_item;
      v_gate := v_original_gate;
      v_action := pg_catalog.gen_random_uuid();

      if v_case.use_new_gate then
        v_item := pg_catalog.gen_random_uuid();
        insert into s2t_fhir.governance_item(
          governance_item_id,baseline_version_id,item_code,classification_value_id,title,created_by_principal_id)
        select v_item,case when v_case.test_no=22 then v_active else v_candidate end,
               'T031-RUNTIME-GOVERNANCE-NEGATIVE',classification_value_id,title,created_by_principal_id
        from s2t_fhir.governance_item where governance_item_id=v_original_item;
      end if;

      insert into s2t_fhir.governance_action(
        governance_action_id,governance_item_id,action_type_value_id,occurred_at,
        actor_principal_id,initiating_human_principal_id,supersedes_action_id,rationale)
      values (v_action,v_item,(
          select v.reference_value_id from s2t_fhir.reference_value v
          join s2t_fhir.reference_domain d using(reference_domain_id)
          where d.domain_code='GOVERNANCE_ACTION_TYPE' and v.value_code=v_case.action_type
        ),pg_catalog.transaction_timestamp(),
        '023c05a0-0000-4000-8000-000000000001','023c05a0-0000-4000-8000-000000000001',
        case when v_case.supersede then v_original_approval end,v_case.test_name);

      if v_case.use_new_gate then
        v_gate := pg_catalog.gen_random_uuid();
        insert into s2t_fhir.release_gate_evaluation(
          release_gate_evaluation_id,baseline_version_id,release_gate_definition_id,artifact_id,
          artifact_digest,validation_ruleset_id,validation_run_id,gate_outcome_value_id,evaluated_at,
          actor_principal_id,initiating_human_principal_id,supersedes_evaluation_id,summary)
        select v_gate,baseline_version_id,release_gate_definition_id,artifact_id,
               artifact_digest,validation_ruleset_id,validation_run_id,gate_outcome_value_id,evaluated_at,
               actor_principal_id,initiating_human_principal_id,v_original_gate,v_case.test_name
        from s2t_fhir.release_gate_evaluation where release_gate_evaluation_id=v_original_gate;

        insert into s2t_fhir.release_gate_result(
          release_gate_evaluation_id,release_gate_requirement_id,requirement_outcome_value_id,
          governance_action_id,evidence_json,explanation)
        select v_gate,r.release_gate_requirement_id,r.requirement_outcome_value_id,
               case when q.requirement_code='GOVERNANCE_APPROVED' then v_action else r.governance_action_id end,
               r.evidence_json,r.explanation
        from s2t_fhir.release_gate_result r
        join s2t_fhir.release_gate_requirement q using(release_gate_requirement_id)
        where r.release_gate_evaluation_id=v_original_gate;
      end if;

      begin
        set local role authenticated;
        perform s2t_fhir_api.promote_candidate_baseline(
          v_candidate,v_context.candidate_lifecycle_event_id,v_context.import_run_id,
          v_gate,v_active,v_active_event,pg_catalog.transaction_timestamp(),v_case.test_name);
      exception when others then
        get stacked diagnostics v_state=returned_sqlstate;
      end;
      raise exception using errcode='P3999',message='rollback governance counterexample';
    exception when sqlstate 'P3999' then
      insert into pg_temp.test_031_results values(
        v_case.test_no,v_case.test_name,
        case when v_state='P3104' then 'PASS' else 'FAIL' end,
        coalesce(v_state,'unexpected promotion success'));
    end;
  end loop;
end
$governance_variants$;

do $promote$
declare v_context s2t_fhir.baseline_candidate_context%rowtype; v_active uuid; v_active_event uuid; v_result jsonb; v_state text;
  v_lifecycle_before_replay bigint;
  v_reconciled jsonb;
begin
  select * into strict v_context from s2t_fhir.baseline_candidate_context where baseline_version_id='023c0511-0000-4000-8000-000000000001';
  select e.baseline_version_id,e.baseline_lifecycle_event_id into strict v_active,v_active_event
  from s2t_fhir.current_baseline_lifecycle_event e join s2t_fhir.reference_value s on s.reference_value_id=e.lifecycle_status_value_id
  where e.baseline_version_id='023c0501-0000-4000-8000-000000000001' and s.value_code='ACTIVE';
  set local role authenticated;
  v_result:=s2t_fhir_api.promote_candidate_baseline(v_context.baseline_version_id,v_context.candidate_lifecycle_event_id,
    v_context.import_run_id,'03100000-0000-4000-8000-000000000003',v_active,v_active_event,
    pg_catalog.transaction_timestamp(),'T031 rollback-only governed Promotion');
  set local role s2t_fhir_owner;
  set constraints all immediate;
  insert into pg_temp.test_031_results values(14,'fully ready Candidate promotes successfully','PASS',v_result::text);
  insert into pg_temp.test_031_results select 15,'previous ACTIVE becomes SUPERSEDED',case when exists(
    select 1 from s2t_fhir.current_baseline_lifecycle_event e join s2t_fhir.reference_value s on s.reference_value_id=e.lifecycle_status_value_id
    where e.baseline_version_id=v_active and s.value_code='SUPERSEDED') then 'PASS' else 'FAIL' end,null;
  insert into pg_temp.test_031_results select 16,'Candidate becomes sole ACTIVE',case when count(*)=1 and bool_and(e.baseline_version_id=v_context.baseline_version_id) then 'PASS' else 'FAIL' end,pg_catalog.format('active leaves=%s',count(*))
    from s2t_fhir.current_baseline_lifecycle_event e join s2t_fhir.baseline_version b using(baseline_version_id) join s2t_fhir.reference_value s on s.reference_value_id=e.lifecycle_status_value_id
    where b.baseline_series_id='023c0500-0000-4000-8000-000000000005' and s.value_code='ACTIVE';
  insert into pg_temp.test_031_results select 17,'activation context and relationship once',case when
    (select count(*) from s2t_fhir.baseline_activation_context where baseline_version_id=v_context.baseline_version_id)=1
    and (select count(*) from s2t_fhir.baseline_relationship where from_baseline_version_id=v_context.baseline_version_id and to_baseline_version_id=v_active)=1 then 'PASS' else 'FAIL' end,null;
  set local role authenticated;
  v_reconciled := s2t_fhir_api.get_candidate_promotion_confirmation(
      't023-conc-pack-20261009-r1-c05-resource',v_context.baseline_version_id,
      v_context.candidate_lifecycle_event_id,v_context.import_run_id,
      '03100000-0000-4000-8000-000000000003');
  set local role s2t_fhir_owner;
  insert into pg_temp.test_031_results select 18,'unknown-outcome reconciliation read-only',case when
    v_reconciled#>>'{reconciliation,applied}'='true'
    and v_reconciled#>>'{reconciliation,isCurrentActive}'='true'
    and v_reconciled#>>'{reconciliation,activeLifecycleEventId}'=v_result->>'activeLifecycleEventId'
    then 'PASS' else 'FAIL' end,'exact activation context proves applied outcome';
  select count(*) into v_lifecycle_before_replay from s2t_fhir.baseline_lifecycle_event
  where baseline_version_id in (v_active,v_context.baseline_version_id);
  begin
    set local role authenticated;
    perform s2t_fhir_api.promote_candidate_baseline(v_context.baseline_version_id,v_context.candidate_lifecycle_event_id,
      v_context.import_run_id,'03100000-0000-4000-8000-000000000003',v_active,v_active_event,
      pg_catalog.transaction_timestamp(),'T031 replay');
    set local role s2t_fhir_owner;
  exception when others then get stacked diagnostics v_state=returned_sqlstate; end;
  insert into pg_temp.test_031_results values(19,'stale replay rejected',case when v_state='P3107' then 'PASS' else 'FAIL' end,v_state);
  insert into pg_temp.test_031_results
  select 20,'stale replay adds no evidence',case when
    (select count(*) from s2t_fhir.baseline_lifecycle_event where baseline_version_id in (v_active,v_context.baseline_version_id))=v_lifecycle_before_replay
    and (select count(*) from s2t_fhir.baseline_activation_context where baseline_version_id=v_context.baseline_version_id)=1
    and (select count(*) from s2t_fhir.baseline_relationship where from_baseline_version_id=v_context.baseline_version_id and to_baseline_version_id=v_active)=1
    then 'PASS' else 'FAIL' end,null;
end
$promote$;

do $assert$
declare
  v_total integer;
  v_pass integer;
  v_fail integer;
  v_failed text;
  v_report jsonb;
begin
  select count(*), count(*) filter(where result='PASS'), count(*) filter(where result<>'PASS'),
         pg_catalog.string_agg(pg_catalog.format('%s:%s:%s',test_no,test_name,coalesce(detail,'')),
                               '; ' order by test_no) filter(where result<>'PASS')
    into v_total,v_pass,v_fail,v_failed from pg_temp.test_031_results;
  if v_total<>25 or v_pass<>25 or v_fail<>0 or exists (
    select 1 from pg_catalog.generate_series(1,25) expected(test_no)
    left join pg_temp.test_031_results actual using(test_no) where actual.test_no is null
  ) then
    raise exception using errcode='P0001',message=pg_catalog.format(
      'MIGRATION 031 RUNTIME ASSERTION FAILED: total=%s pass=%s fail=%s; failed_tests=%s',
      v_total,v_pass,v_fail,coalesce(v_failed,'<none>'));
  end if;
  v_report := pg_catalog.jsonb_build_object(
    'total_tests',v_total, 'pass_count',v_pass, 'fail_count',v_fail,
    'failed_tests',coalesce(v_failed,'<none>'), 'overall_runtime_result','PASS',
    'before',current_setting('s2t_fhir.test031_before')::jsonb);
  -- Carry only the asserted verdict and the captured baseline across ROLLBACK.
  execute pg_catalog.format('prepare test_031_passed as select %L::jsonb',v_report::text);
end
$assert$;

rollback;

do $restore_assert$
declare
  v_report jsonb;
  v_before jsonb;
  v_after jsonb;
  v_scope_exact boolean;
begin
  if not exists (select 1 from pg_catalog.pg_prepared_statements where name='test_031_passed') then
    raise exception using errcode='P0001',message='031 runtime PASS verdict missing or PostgreSQL session changed';
  end if;
  execute 'execute test_031_passed' into strict v_report;
  deallocate test_031_passed;
  v_before := v_report->'before';

  perform pg_catalog.set_config('TimeZone','UTC',true);
  execute 'execute test_031_snapshot' into strict v_after,v_scope_exact;
  deallocate test_031_snapshot;

  if v_scope_exact is distinct from true or v_before is distinct from v_after then
    raise exception using errcode='P0001',message='MIGRATION 031 ROLLBACK RESTORATION FAILED',
      detail=pg_catalog.format('fingerprint_before=%s fingerprint_after=%s',
                               md5(v_before::text),md5(v_after::text));
  end if;

  perform pg_catalog.set_config('s2t_fhir.test031_report',(
    (v_report-'before') || pg_catalog.jsonb_build_object(
      'rollback_restoration_result','PASS', 'fingerprint_before',md5(v_before::text),
      'fingerprint_after',md5(v_after::text), 'fingerprint_restored',true,
      'overall_runtime_and_rollback_result','PASS')
  )::text,false);
end
$restore_assert$;

with captured as materialized (
  select current_setting('s2t_fhir.test031_report')::jsonb as report
), cleared as materialized (
  select report, pg_catalog.set_config('s2t_fhir.test031_report','',false) from captured
)
select result.*
from cleared
cross join lateral pg_catalog.jsonb_to_record(report) as result(
  total_tests integer, pass_count integer, fail_count integer, failed_tests text,
  overall_runtime_result text, rollback_restoration_result text,
  fingerprint_before text, fingerprint_after text, fingerprint_restored boolean,
  overall_runtime_and_rollback_result text
);
