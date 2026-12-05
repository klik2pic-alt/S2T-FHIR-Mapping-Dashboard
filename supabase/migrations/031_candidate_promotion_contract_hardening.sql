begin;

set role s2t_fhir_owner;

do $precondition$
begin
  if pg_catalog.to_regprocedure(
       's2t_fhir_api.promote_candidate_baseline(uuid,uuid,uuid,uuid,uuid,uuid,timestamp with time zone,text)'
     ) is null
     or pg_catalog.to_regprocedure(
       's2t_fhir_api.get_candidate_promotion_readiness(text,uuid,uuid,uuid,uuid,timestamp with time zone)'
     ) is null then
    raise exception '031 precondition: Migration 025 Promotion contracts are missing'
      using errcode = '55000';
  end if;

  if pg_catalog.to_regprocedure(
       's2t_fhir._candidate_promotion_governance_state(uuid,uuid)'
     ) is not null
     or pg_catalog.to_regprocedure(
       's2t_fhir_api._get_candidate_promotion_readiness_legacy_031(text,uuid,uuid,uuid,uuid,timestamp with time zone)'
     ) is not null
     or pg_catalog.to_regprocedure(
       's2t_fhir_api.get_candidate_promotion_confirmation(text,uuid,uuid,uuid,uuid)'
     ) is not null then
    raise exception '031 precondition: Promotion hardening objects already exist'
      using errcode = '55000';
  end if;
end
$precondition$;

-- A passing blocking GOVERNANCE_APPROVED result counts only when it points to
-- the unique current APPROVED action for a governance item on this baseline.
create function s2t_fhir._candidate_promotion_governance_state(
  p_baseline_version_id uuid,
  p_release_gate_evaluation_id uuid
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_requirement_count integer;
  v_complete_count integer;
  v_result_id uuid;
  v_action_id uuid;
  v_item_id uuid;
  v_occurred_at timestamptz;
  v_recorded_at timestamptz;
begin
  select count(*),
         count(*) filter (
           where outcome_domain.domain_code = 'REQUIREMENT_OUTCOME'
             and outcome.value_code = 'PASSED'
             and result.governance_action_id is not null
             and item.baseline_version_id = p_baseline_version_id
             and action_domain.domain_code = 'GOVERNANCE_ACTION_TYPE'
             and action_type.value_code = 'APPROVED'
             and not exists (
               select 1
               from s2t_fhir.governance_action successor
               where successor.supersedes_action_id = action.governance_action_id
             )
             and 1 = (
               select count(*)
               from s2t_fhir.governance_action leaf
               where leaf.governance_item_id = item.governance_item_id
                 and not exists (
                   select 1
                   from s2t_fhir.governance_action leaf_successor
                   where leaf_successor.supersedes_action_id = leaf.governance_action_id
                 )
             )
         ),
         min(result.release_gate_result_id::text)::uuid,
         min(result.governance_action_id::text)::uuid,
         min(item.governance_item_id::text)::uuid,
         min(action.occurred_at),
         min(action.recorded_at)
    into v_requirement_count, v_complete_count, v_result_id, v_action_id,
         v_item_id, v_occurred_at, v_recorded_at
  from s2t_fhir.release_gate_evaluation gate
  join s2t_fhir.release_gate_requirement requirement
    on requirement.release_gate_definition_id = gate.release_gate_definition_id
   and requirement.requirement_code = 'GOVERNANCE_APPROVED'
   and requirement.is_blocking
  left join s2t_fhir.release_gate_result result
    on result.release_gate_evaluation_id = gate.release_gate_evaluation_id
   and result.release_gate_requirement_id = requirement.release_gate_requirement_id
  left join s2t_fhir.reference_value outcome
    on outcome.reference_value_id = result.requirement_outcome_value_id
  left join s2t_fhir.reference_domain outcome_domain
    on outcome_domain.reference_domain_id = outcome.reference_domain_id
   and outcome_domain.domain_code = 'REQUIREMENT_OUTCOME'
  left join s2t_fhir.governance_action action
    on action.governance_action_id = result.governance_action_id
  left join s2t_fhir.governance_item item
    on item.governance_item_id = action.governance_item_id
  left join s2t_fhir.reference_value action_type
    on action_type.reference_value_id = action.action_type_value_id
  left join s2t_fhir.reference_domain action_domain
    on action_domain.reference_domain_id = action_type.reference_domain_id
   and action_domain.domain_code = 'GOVERNANCE_ACTION_TYPE'
  where gate.release_gate_evaluation_id = p_release_gate_evaluation_id
    and gate.baseline_version_id = p_baseline_version_id;

  return pg_catalog.jsonb_build_object(
    'complete', v_requirement_count = 1 and v_complete_count = 1,
    'requirementCount', v_requirement_count,
    'matchingApprovalCount', v_complete_count,
    'releaseGateResultId', v_result_id,
    'governanceActionId', v_action_id,
    'governanceItemId', v_item_id,
    'occurredAt', v_occurred_at,
    'recordedAt', v_recorded_at
  );
end
$function$;

-- Retain the exact Migration 025 implementation behind a private name, then
-- restore the public signature with the additional authoritative blocker.
alter function s2t_fhir_api.get_candidate_promotion_readiness(
  text,uuid,uuid,uuid,uuid,timestamptz
) rename to _get_candidate_promotion_readiness_legacy_031;

revoke all on function s2t_fhir_api._get_candidate_promotion_readiness_legacy_031(
  text,uuid,uuid,uuid,uuid,timestamptz
) from public,anon,authenticated,service_role;

create function s2t_fhir_api.get_candidate_promotion_readiness(
  p_resource_config_id text,
  p_expected_candidate_baseline_version_id uuid,
  p_expected_candidate_lifecycle_event_id uuid,
  p_expected_active_baseline_version_id uuid,
  p_expected_active_lifecycle_event_id uuid,
  p_proposed_occurred_at timestamptz default pg_catalog.transaction_timestamp()
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $function$
declare
  v_result jsonb;
  v_governance jsonb;
  v_candidate_id uuid;
  v_gate_id uuid;
begin
  v_result := s2t_fhir_api._get_candidate_promotion_readiness_legacy_031(
    p_resource_config_id,
    p_expected_candidate_baseline_version_id,
    p_expected_candidate_lifecycle_event_id,
    p_expected_active_baseline_version_id,
    p_expected_active_lifecycle_event_id,
    p_proposed_occurred_at
  );
  v_candidate_id := nullif(v_result #>> '{expected,candidateBaselineVersionId}','')::uuid;
  v_gate_id := nullif(v_result #>> '{expected,releaseGateEvaluationId}','')::uuid;
  if v_candidate_id is not null then
    v_governance := s2t_fhir._candidate_promotion_governance_state(v_candidate_id,v_gate_id);
    if not coalesce((v_governance ->> 'complete')::boolean,false) then
      v_result := pg_catalog.jsonb_set(v_result,'{ready}','false'::jsonb);
      v_result := pg_catalog.jsonb_set(
        v_result,'{blockers}',coalesce(v_result->'blockers','[]'::jsonb) ||
        pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('code','GOVERNANCE_INCOMPLETE'))
      );
    elsif p_proposed_occurred_at < (v_governance ->> 'recordedAt')::timestamptz then
      v_result := pg_catalog.jsonb_set(v_result,'{ready}','false'::jsonb);
      v_result := pg_catalog.jsonb_set(v_result,'{blockers}',(v_result->'blockers') ||
        pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('code','EFFECTIVE_TIME_BEFORE_EVIDENCE')));
    end if;
  end if;
  if p_proposed_occurred_at > pg_catalog.transaction_timestamp() then
    v_result := pg_catalog.jsonb_set(v_result,'{ready}','false'::jsonb);
    v_result := pg_catalog.jsonb_set(v_result,'{blockers}',(v_result->'blockers') ||
      pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('code','EFFECTIVE_TIME_IN_FUTURE')));
  end if;
  return v_result;
end
$function$;

-- The Migration 025 trigger runs first (alphabetical trigger order), acquiring
-- the series/Candidate/ACTIVE/gate locks. This trigger then locks governance
-- evidence and proves that the same current approval still authorizes activation.
create function s2t_fhir.validate_candidate_promotion_governance()
returns trigger
language plpgsql
volatile
security definer
set search_path = ''
as $function$
declare
  v_state jsonb;
  v_item_id uuid;
  v_action_id uuid;
  v_result_id uuid;
begin
  -- A fresh snapshot after waiting for FK writers is required to prove that
  -- no new approval leaf committed while we waited on the item/action locks.
  if pg_catalog.current_setting('transaction_isolation') <> 'read committed' then
    raise exception using errcode='P3108', message='PROMOTE_CONFLICT';
  end if;
  v_state := s2t_fhir._candidate_promotion_governance_state(
    new.baseline_version_id,
    new.release_gate_evaluation_id
  );

  if not coalesce((v_state ->> 'complete')::boolean, false) then
    raise exception using
      errcode = 'P3104',
      message = 'PROMOTE_GOVERNANCE_INCOMPLETE';
  end if;

  v_item_id := (v_state ->> 'governanceItemId')::uuid;
  v_action_id := (v_state ->> 'governanceActionId')::uuid;
  v_result_id := (v_state ->> 'releaseGateResultId')::uuid;

  perform 1 from s2t_fhir.release_gate_result result
  where result.release_gate_result_id = v_result_id for update;
  perform 1 from s2t_fhir.governance_item item
  where item.governance_item_id = v_item_id for update;
  perform 1 from s2t_fhir.governance_action action
  where action.governance_action_id = v_action_id for update;

  v_state := s2t_fhir._candidate_promotion_governance_state(
    new.baseline_version_id,
    new.release_gate_evaluation_id
  );
  if not coalesce((v_state ->> 'complete')::boolean, false) then
    raise exception using
      errcode = 'P3104',
      message = 'PROMOTE_GOVERNANCE_INCOMPLETE';
  end if;
  if new.effective_at < (v_state ->> 'recordedAt')::timestamptz then
    raise exception using errcode='P3106', message='PROMOTE_EFFECTIVE_TIME_INVALID';
  end if;
  return new;
end
$function$;

create trigger baseline_activation_context_z_governance_trg
before insert on s2t_fhir.baseline_activation_context
for each row execute function s2t_fhir.validate_candidate_promotion_governance();

-- One browser-safe confirmation snapshot. It deliberately contains no actor,
-- principal, grant, token, or other spoofable authority field.
create function s2t_fhir_api.get_candidate_promotion_confirmation(
  p_resource_config_id text,
  p_reconcile_candidate_baseline_version_id uuid default null,
  p_reconcile_candidate_lifecycle_event_id uuid default null,
  p_reconcile_import_run_id uuid default null,
  p_reconcile_release_gate_evaluation_id uuid default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $function$
declare
  v_principal_id uuid;
  v_can_review boolean;
  v_can_promote boolean;
  v_snapshot jsonb;
  v_candidate jsonb;
  v_active jsonb;
  v_readiness jsonb;
  v_governance jsonb;
  v_gate_id uuid;
  v_candidate_id uuid;
  v_candidate_event_id uuid;
  v_import_id uuid;
  v_mapping_count bigint := 0;
  v_reviewed_count bigint := 0;
  v_closed_count bigint := 0;
  v_open_count bigint := 0;
  v_last_review_at timestamptz;
  v_last_session_end timestamptz;
  v_requirements jsonb := '[]'::jsonb;
  v_blockers jsonb;
  v_minimum_effective_at timestamptz;
  v_proposed_effective_at timestamptz := pg_catalog.transaction_timestamp();
  v_reconciliation jsonb := 'null'::jsonb;
begin
  begin
    v_principal_id := s2t_fhir_api._resolve_authenticated_principal();
    select c.can_review_candidate, c.can_promote_candidate
      into strict v_can_review, v_can_promote
    from s2t_fhir_api._candidate_ui_capability_state(v_principal_id) c;
  exception when insufficient_privilege then
    raise exception using errcode = 'P3109', message = 'PROMOTE_CAPABILITY_REQUIRED';
  end;
  if not v_can_review and not v_can_promote then
    raise exception using errcode = 'P3109', message = 'PROMOTE_CAPABILITY_REQUIRED';
  end if;

  begin
    v_snapshot := s2t_fhir_api._candidate_ui_snapshot(p_resource_config_id);
  exception when check_violation then
    raise exception using errcode = 'P3108', message = 'PROMOTE_CONFLICT';
  when invalid_parameter_value or no_data_found then
    raise exception using errcode = 'P3100', message = 'PROMOTE_NOT_READY';
  end;
  v_candidate := v_snapshot -> 'candidate';
  v_active := v_snapshot -> 'active';

  if pg_catalog.num_nonnulls(
       p_reconcile_candidate_baseline_version_id,
       p_reconcile_candidate_lifecycle_event_id,
       p_reconcile_import_run_id,
       p_reconcile_release_gate_evaluation_id
     ) not in (0,4) then
    raise exception using errcode='22023',message='reconciliation identities must be supplied together';
  end if;

  if p_reconcile_candidate_baseline_version_id is not null then
    select pg_catalog.jsonb_build_object(
             'applied', true,
             'baselineActivationContextId', context.baseline_activation_context_id,
             'priorActiveBaselineVersionId', context.prior_active_baseline_version_id,
             'priorActiveLifecycleEventId', context.prior_active_lifecycle_event_id,
             'isCurrentActive', coalesce(context.active_lifecycle_event_id =
               (v_active ->> 'lifecycleEventId')::uuid, false),
             'activeLifecycleEventId', context.active_lifecycle_event_id,
             'supersededLifecycleEventId', context.prior_active_superseded_event_id,
             'effectiveAt', context.effective_at)
      into v_reconciliation
    from s2t_fhir.baseline_activation_context context
    join s2t_fhir.baseline_version baseline using (baseline_version_id)
    where context.baseline_version_id = p_reconcile_candidate_baseline_version_id
      and baseline.baseline_series_id = (v_snapshot #>> '{resource,baselineSeriesId}')::uuid
      and context.candidate_lifecycle_event_id = p_reconcile_candidate_lifecycle_event_id
      and context.import_run_id = p_reconcile_import_run_id
      and context.release_gate_evaluation_id = p_reconcile_release_gate_evaluation_id;
  end if;

  if v_candidate = 'null'::jsonb then
    return v_snapshot || pg_catalog.jsonb_build_object(
      'active', case when v_active = 'null'::jsonb then v_active else v_active || pg_catalog.jsonb_build_object(
        'versionLabel', (select version_label from s2t_fhir.baseline_version
                         where baseline_version_id = (v_active ->> 'baselineVersionId')::uuid)) end,
      'review', pg_catalog.jsonb_build_object('total', 0, 'completed', 0, 'incomplete', 0,
        'closedSessionCount', 0, 'hasOpenSession', false),
      'governance', pg_catalog.jsonb_build_object('complete', false),
      'releaseGateRequirements', '[]'::jsonb,
      'readiness', pg_catalog.jsonb_build_object('ready', false,
        'canPromoteCandidate', v_can_promote,
        'blockers', pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('code','NO_CURRENT_CANDIDATE'))),
      'expected', 'null'::jsonb,
      'reconciliation', coalesce(v_reconciliation, 'null'::jsonb),
      'observedAt', v_proposed_effective_at
    );
  end if;

  v_candidate_id := (v_candidate ->> 'baselineVersionId')::uuid;
  v_candidate_event_id := (v_candidate ->> 'lifecycleEventId')::uuid;
  v_import_id := (v_candidate ->> 'importRunId')::uuid;
  v_gate_id := nullif(v_snapshot #>> '{releaseGate,releaseGateEvaluationId}', '')::uuid;

  v_readiness := s2t_fhir._evaluate_candidate_promotion_readiness(
    v_candidate_id, v_candidate_event_id, v_import_id, v_gate_id,
    nullif(v_active ->> 'baselineVersionId', '')::uuid,
    nullif(v_active ->> 'lifecycleEventId', '')::uuid,
    v_proposed_effective_at, false, true
  ) - 'legacyFailure';
  v_governance := s2t_fhir._candidate_promotion_governance_state(v_candidate_id, v_gate_id);
  v_blockers := coalesce(v_readiness -> 'blockers', '[]'::jsonb);
  if not coalesce((v_governance ->> 'complete')::boolean, false) then
    v_blockers := v_blockers || pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object('code', 'GOVERNANCE_INCOMPLETE'));
  end if;
  if not v_can_promote then
    v_blockers := v_blockers || pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object('code', 'PROMOTE_CAPABILITY_MISSING'));
  end if;

  with nodes as (
    select n.mapping_record_id
    from s2t_fhir_api._candidate_mapping_nodes(v_candidate_id, v_candidate_event_id) n
  )
  select count(*), count(*) filter (
           where review.review_status = 'REVIEWED'
             and event.review_target_lifecycle_event_id = v_candidate_event_id),
         max(event.occurred_at)
    into v_mapping_count, v_reviewed_count, v_last_review_at
  from nodes
  left join s2t_fhir.current_mapping_review review
    on review.baseline_version_id = v_candidate_id
   and review.mapping_record_id = nodes.mapping_record_id
  left join s2t_fhir.mapping_review_event event
    on event.mapping_review_event_id = review.mapping_review_event_id;

  select count(*) filter (where ended_at is not null),
         count(*) filter (where ended_at is null), max(ended_at)
    into v_closed_count, v_open_count, v_last_session_end
  from s2t_fhir.review_session
  where baseline_version_id = v_candidate_id
    and review_target_lifecycle_event_id = v_candidate_event_id;

  select coalesce(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
           'code', requirement.requirement_code,
           'blocking', requirement.is_blocking,
           'outcome', outcome.value_code
         ) order by requirement.sequence_number), '[]'::jsonb)
    into v_requirements
  from s2t_fhir.release_gate_evaluation gate
  join s2t_fhir.release_gate_requirement requirement
    on requirement.release_gate_definition_id = gate.release_gate_definition_id
  left join s2t_fhir.release_gate_result result
    on result.release_gate_evaluation_id = gate.release_gate_evaluation_id
   and result.release_gate_requirement_id = requirement.release_gate_requirement_id
  left join s2t_fhir.reference_value outcome
    on outcome.reference_value_id = result.requirement_outcome_value_id
  where gate.release_gate_evaluation_id = v_gate_id;

  select max(evidence_time) into v_minimum_effective_at
  from (values
    ((v_candidate ->> 'lifecycleEffectiveAt')::timestamptz),
    ((v_candidate ->> 'publicationEffectiveAt')::timestamptz),
    (nullif(v_snapshot #>> '{releaseGate,evaluatedAt}', '')::timestamptz),
    ((select recorded_at from s2t_fhir.release_gate_evaluation where release_gate_evaluation_id=v_gate_id)),
    ((select completed_at from s2t_fhir.import_run where import_run_id=v_import_id)),
    (v_last_review_at),
    (v_last_session_end),
    (nullif(v_governance ->> 'occurredAt', '')::timestamptz),
    (nullif(v_governance ->> 'recordedAt', '')::timestamptz),
    (nullif(v_active ->> 'lifecycleEffectiveAt', '')::timestamptz)
  ) evidence(evidence_time);
  if v_proposed_effective_at < v_minimum_effective_at
     and not (v_blockers @> '[{"code":"EFFECTIVE_TIME_BEFORE_EVIDENCE"}]'::jsonb) then
    v_blockers := v_blockers || pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object('code','EFFECTIVE_TIME_BEFORE_EVIDENCE'));
  end if;

  return v_snapshot || pg_catalog.jsonb_build_object(
    'candidate', v_candidate || pg_catalog.jsonb_build_object(
      'versionLabel', (select version_label from s2t_fhir.baseline_version where baseline_version_id = v_candidate_id)),
    'active', case when v_active = 'null'::jsonb then v_active else v_active || pg_catalog.jsonb_build_object(
      'versionLabel', (select version_label from s2t_fhir.baseline_version where baseline_version_id = (v_active ->> 'baselineVersionId')::uuid)) end,
    'review', pg_catalog.jsonb_build_object(
      'total', v_mapping_count, 'completed', v_reviewed_count,
      'incomplete', v_mapping_count - v_reviewed_count,
      'closedSessionCount', v_closed_count, 'hasOpenSession', v_open_count > 0),
    'governance', v_governance,
    'releaseGateRequirements', v_requirements,
    'readiness', pg_catalog.jsonb_build_object(
      'ready', pg_catalog.jsonb_array_length(v_blockers) = 0,
      'canPromoteCandidate', v_can_promote,
      'blockers', v_blockers),
    'expected', pg_catalog.jsonb_build_object(
      'candidateBaselineVersionId', v_candidate_id,
      'candidateLifecycleEventId', v_candidate_event_id,
      'importRunId', v_import_id,
      'releaseGateEvaluationId', v_gate_id,
      'activeBaselineVersionId', v_active ->> 'baselineVersionId',
      'activeLifecycleEventId', v_active ->> 'lifecycleEventId',
      'proposedOccurredAt', v_proposed_effective_at,
      'minimumEffectiveAt', v_minimum_effective_at,
      'supersessionReasonRequired', v_active <> 'null'::jsonb),
    'reconciliation', coalesce(v_reconciliation, 'null'::jsonb),
    'observedAt', v_proposed_effective_at
  );
end
$function$;

-- Preserve the direct authenticated RPC and user authority. Only failures are
-- normalized; the private mutation and all existing locks/writes are unchanged.
create or replace function s2t_fhir_api.promote_candidate_baseline(
  p_candidate_baseline_version_id uuid,
  p_expected_candidate_lifecycle_event_id uuid,
  p_expected_import_run_id uuid,
  p_expected_release_gate_evaluation_id uuid,
  p_expected_active_baseline_version_id uuid,
  p_expected_active_lifecycle_event_id uuid,
  p_occurred_at timestamptz,
  p_supersession_reason text
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $function$
declare
  v_actor_principal_id uuid;
  v_state text;
  v_evaluation jsonb;
begin
  begin
    v_actor_principal_id := s2t_fhir_api._require_authenticated_baseline_capability('S2T_BASELINE_PROMOTE');
  exception when insufficient_privilege then
    raise exception using errcode = 'P3109', message = 'PROMOTE_CAPABILITY_REQUIRED';
  end;

  if p_occurred_at is null or p_occurred_at > pg_catalog.transaction_timestamp() then
    raise exception using errcode = 'P3106', message = 'PROMOTE_EFFECTIVE_TIME_INVALID';
  end if;
  if (p_expected_active_baseline_version_id is not null or p_supersession_reason is not null)
     and not coalesce(p_supersession_reason ~ '[^[:space:]]', false) then
    raise exception using errcode = 'P3100', message = 'PROMOTE_NOT_READY';
  end if;

  begin
    return s2t_fhir.promote_current_candidate(
      p_candidate_baseline_version_id, p_expected_candidate_lifecycle_event_id,
      p_expected_import_run_id, p_expected_release_gate_evaluation_id,
      p_expected_active_baseline_version_id, p_expected_active_lifecycle_event_id,
      p_occurred_at, p_supersession_reason,
      v_actor_principal_id, v_actor_principal_id
    );
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate;
    if v_state in ('P3104','P3106','P3108') then raise; end if;
    if exists (
      select 1 from s2t_fhir.baseline_activation_context context
      where context.baseline_version_id = p_candidate_baseline_version_id
        and context.candidate_lifecycle_event_id = p_expected_candidate_lifecycle_event_id
        and context.import_run_id = p_expected_import_run_id
        and context.release_gate_evaluation_id = p_expected_release_gate_evaluation_id
    ) then
      raise exception using errcode = 'P3107', message = 'PROMOTE_ALREADY_APPLIED';
    elsif not exists (
      select 1 from s2t_fhir.baseline_candidate_context context
      join s2t_fhir.current_baseline_lifecycle_event leaf
        on leaf.baseline_lifecycle_event_id=context.candidate_lifecycle_event_id
      where context.baseline_version_id = p_candidate_baseline_version_id
        and context.candidate_lifecycle_event_id = p_expected_candidate_lifecycle_event_id
        and context.import_run_id = p_expected_import_run_id
    ) then
      raise exception using errcode = 'P3101', message = 'PROMOTE_STALE_CANDIDATE';
    else
      v_evaluation := s2t_fhir._evaluate_candidate_promotion_readiness(
        p_candidate_baseline_version_id,
        p_expected_candidate_lifecycle_event_id,
        p_expected_import_run_id,
        p_expected_release_gate_evaluation_id,
        p_expected_active_baseline_version_id,
        p_expected_active_lifecycle_event_id,
        p_occurred_at,
        true,
        true
      );
    end if;

    if v_evaluation -> 'blockers' @> '[{"code":"ACTIVE_CONTEXT_STALE"}]'::jsonb then
      raise exception using errcode = 'P3102', message = 'PROMOTE_ACTIVE_BASELINE_CHANGED';
    elsif p_expected_release_gate_evaluation_id is null
       or v_evaluation -> 'blockers' @> '[{"code":"RELEASE_GATE_MISSING"}]'::jsonb
       or v_evaluation -> 'blockers' @> '[{"code":"RELEASE_GATE_NOT_PASSED"}]'::jsonb
       or v_evaluation -> 'blockers' @> '[{"code":"VALIDATION_MISSING"}]'::jsonb
       or v_evaluation -> 'blockers' @> '[{"code":"EVIDENCE_INTEGRITY_INVALID"}]'::jsonb then
      raise exception using errcode = 'P3105', message = 'PROMOTE_RELEASE_GATE_BLOCKED';
    elsif v_evaluation -> 'blockers' @> '[{"code":"REVIEW_INCOMPLETE"}]'::jsonb
       or v_evaluation -> 'blockers' @> '[{"code":"NO_CANDIDATE_MAPPINGS"}]'::jsonb
       or v_evaluation -> 'blockers' @> '[{"code":"CLOSED_REVIEW_SESSION_MISSING"}]'::jsonb
       or v_evaluation -> 'blockers' @> '[{"code":"OPEN_REVIEW_SESSION_EXISTS"}]'::jsonb then
      raise exception using errcode = 'P3103', message = 'PROMOTE_REVIEW_INCOMPLETE';
    elsif v_evaluation -> 'blockers' @> '[{"code":"EFFECTIVE_TIME_BEFORE_EVIDENCE"}]'::jsonb then
      raise exception using errcode = 'P3106', message = 'PROMOTE_EFFECTIVE_TIME_INVALID';
    elsif v_state in ('23505','40001','40P01') then
      raise exception using errcode = 'P3108', message = 'PROMOTE_CONFLICT';
    else
      raise exception using errcode = 'P3100', message = 'PROMOTE_NOT_READY';
    end if;
  end;
end
$function$;

alter function s2t_fhir._candidate_promotion_governance_state(uuid,uuid) owner to s2t_fhir_owner;
alter function s2t_fhir_api._get_candidate_promotion_readiness_legacy_031(text,uuid,uuid,uuid,uuid,timestamptz) owner to s2t_fhir_owner;
alter function s2t_fhir_api.get_candidate_promotion_readiness(text,uuid,uuid,uuid,uuid,timestamptz) owner to s2t_fhir_owner;
alter function s2t_fhir.validate_candidate_promotion_governance() owner to s2t_fhir_owner;
alter function s2t_fhir_api.get_candidate_promotion_confirmation(text,uuid,uuid,uuid,uuid) owner to s2t_fhir_owner;
alter function s2t_fhir_api.promote_candidate_baseline(uuid,uuid,uuid,uuid,uuid,uuid,timestamptz,text) owner to s2t_fhir_owner;

revoke all on function s2t_fhir._candidate_promotion_governance_state(uuid,uuid) from public, anon, authenticated, service_role;
revoke all on function s2t_fhir_api._get_candidate_promotion_readiness_legacy_031(text,uuid,uuid,uuid,uuid,timestamptz) from public, anon, authenticated, service_role;
revoke all on function s2t_fhir_api.get_candidate_promotion_readiness(text,uuid,uuid,uuid,uuid,timestamptz) from public, anon, authenticated, service_role;
revoke all on function s2t_fhir.validate_candidate_promotion_governance() from public, anon, authenticated, service_role;
revoke all on function s2t_fhir_api.get_candidate_promotion_confirmation(text,uuid,uuid,uuid,uuid) from public, anon, authenticated, service_role;
grant execute on function s2t_fhir_api.get_candidate_promotion_confirmation(text,uuid,uuid,uuid,uuid) to authenticated;
grant execute on function s2t_fhir_api.get_candidate_promotion_readiness(text,uuid,uuid,uuid,uuid,timestamptz) to authenticated;

comment on function s2t_fhir_api.get_candidate_promotion_confirmation(text,uuid,uuid,uuid,uuid) is
  'Authenticated authoritative Candidate Promotion confirmation, exact optimistic identities, readiness, governance, and reconciliation snapshot.';

reset role;

commit;
