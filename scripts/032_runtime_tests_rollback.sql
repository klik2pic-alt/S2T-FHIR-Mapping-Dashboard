-- Full synthetic acceptance. Use a scratch migrated database with an empty CATO
-- series namespace, never the populated retained Candidate/ACTIVE deployment.
begin isolation level read committed;
set local role s2t_fhir_owner;
do $runtime$
declare
  human_id uuid := pg_catalog.gen_random_uuid();
  service_id uuid := pg_catalog.gen_random_uuid();
  admin_id uuid;
  reviewer_id uuid := pg_catalog.gen_random_uuid();
  uploader_id uuid := pg_catalog.gen_random_uuid();
  promoter_id uuid := pg_catalog.gen_random_uuid();
  series_id uuid := '03200000-0000-4000-8000-000000000001';
  subject uuid := pg_catalog.gen_random_uuid();
  reviewer_subject uuid := pg_catalog.gen_random_uuid();
  uploader_subject uuid := pg_catalog.gen_random_uuid();
  promoter_subject uuid := pg_catalog.gen_random_uuid();
  req uuid;
  att uuid := pg_catalog.gen_random_uuid();
  digest bytea := pg_catalog.sha256(pg_catalog.convert_to('032 synthetic observed bytes','UTF8'));
  fingerprint bytea := pg_catalog.sha256(pg_catalog.convert_to('032 synthetic fingerprint','UTF8'));
  configuration bytea := pg_catalog.decode('784dcb2eb8c59b2248e23af510602d483126004f4745b6c7e230cc3f23373c7d','hex');
  summary jsonb := '{"candidateCount":293,"acceptedCount":293,"warningCount":0,"errorCount":0,"quarantinedCount":0}';
  manifest jsonb;
  batch record;
  published jsonb;
  approval jsonb;
  replay jsonb;
  state jsonb;
  baseline uuid;
  lifecycle uuid;
  review_session_id uuid;
  denied_subject uuid;
  mode text := coalesce(nullif(current_setting('s2t_fhir.test032_case',true),''),'standard');
  legacy_validation_id uuid;
  fixture_item uuid;
  fixture_gate_definition uuid;
  expected_failure text;
  actual_failure text;
begin
  if exists (select 1 from pg_catalog.pg_prepared_statements where name='test_032_pass') then
    deallocate test_032_pass;
  end if;
  if mode not in ('standard','legacy','coordinate') then raise exception '032 unknown test case'; end if;
  if exists (select 1 from s2t_fhir.baseline_series where source_system='CATO' and fhir_resource='MedicationRequest')
  then raise exception '032 runtime requires a scratch database with no retained CATO series'; end if;

  insert into s2t_fhir.baseline_series(baseline_series_id,source_system,fhir_resource,baseline_type_value_id)
  select series_id,'CATO','MedicationRequest',v.reference_value_id
  from s2t_fhir.reference_value v join s2t_fhir.reference_domain d using(reference_domain_id)
  where d.domain_code='BASELINE_TYPE' and v.value_code='HUMAN_WORKING_DRAFT';
  insert into s2t_fhir.principal(principal_id,principal_kind_value_id,external_issuer,external_subject,display_name)
  select t.id,v.reference_value_id,t.issuer,t.sub,'032 synthetic principal'
  from (values (human_id,'HUMAN','supabase-auth',subject::text),
               (reviewer_id,'HUMAN','supabase-auth',reviewer_subject::text),
               (uploader_id,'HUMAN','supabase-auth',uploader_subject::text),
               (promoter_id,'HUMAN','supabase-auth',promoter_subject::text),
               (service_id,'SERVICE','032-fixture','service')) t(id,kind,issuer,sub)
  join s2t_fhir.reference_value v on v.value_code=t.kind
  join s2t_fhir.reference_domain d on d.reference_domain_id=v.reference_domain_id and d.domain_code='PRINCIPAL_KIND';
  select principal_id into strict admin_id from s2t_fhir.principal
  where external_issuer='postgres-role' and external_subject='s2t_fhir_importer' and disabled_at is null;
  perform s2t_fhir.grant_baseline_action(human_id,'S2T_BASELINE_APPROVE',admin_id);
  perform s2t_fhir.grant_baseline_action(uploader_id,'S2T_BASELINE_UPLOAD',admin_id);
  perform s2t_fhir.grant_baseline_action(promoter_id,'S2T_BASELINE_PROMOTE',admin_id);
  perform s2t_fhir.grant_review_write(reviewer_id,admin_id);

  set local role authenticated;
  perform pg_catalog.set_config('request.jwt.claim.sub',uploader_subject::text,true);
  req := (s2t_fhir_api.begin_candidate_import(
    'medication-request-cato','T032-RUNTIME','T032-original.xlsx',32,pg_catalog.gen_random_uuid(),null,null
  )->>'requestId')::uuid;
  set local role service_role;
  perform s2t_fhir_api._service_accept_candidate_import_upload(req,digest,32,
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',transaction_timestamp(),service_id,gen_random_uuid());
  perform s2t_fhir_api._service_begin_candidate_import_validation(req,'exceljs','4.4.0',
    'CATO-MEDICATIONREQUEST-XLSX-v1',configuration,att,transaction_timestamp()+interval '10 minutes',service_id,gen_random_uuid());

  select jsonb_agg(jsonb_build_object('sheetName',sheet,'sheetOrder',ord,'classification','AUTHORITATIVE',
    'isPresent',true,'isAuthoritative',true,'headerRowNumber',header_row,'candidateRange',coord,
    'governedColumnRange',cols,'candidateRowCount',n)) into manifest
  from (values ('S2T MedicationRequestCato',1,1,'A2:Q239','A:Q',238),
               ('Cato Status Mapping',2,5,'A7:H13;A15:H15;A17:H17','A:H',9),
               ('הנחיות נוספות מעודכן',3,2,'A3:F7;A9:F49','A:F',46)
  ) m(sheet,ord,header_row,coord,cols,n);

  for batch in
    with ranges(sheet,kind,col,first_row,last_row) as (values
      ('S2T MedicationRequestCato','ELEMENT_MAPPING','Q',2,238),
      ('S2T MedicationRequestCato','ELEMENT_MAPPING','Q',case when mode='coordinate' then 240 else 239 end,
        case when mode='coordinate' then 240 else 239 end),
      ('Cato Status Mapping','STATUS_MAPPING_RULE','H',7,13),
      ('Cato Status Mapping','STATUS_MAPPING_RULE','H',15,15),
      ('Cato Status Mapping','STATUS_MAPPING_RULE','H',17,17),
      ('הנחיות נוספות מעודכן','GOVERNANCE_GUIDANCE','F',3,7),
      ('הנחיות נוספות מעודכן','GOVERNANCE_GUIDANCE','F',9,49)
    ), rows as (
      select ranges.*,n,format('A%s:%s%s',n,col,n) as coord, kind||'-'||n as token,
        (row_number() over(order by kind,n)-1)/100 as batch_no
      from ranges cross join lateral generate_series(first_row,last_row) n
    )
    select batch_no::int, jsonb_agg(jsonb_build_object(
      'sourceSheetName',sheet,'sourceRowNumber',n,'sourceCellRange',coord,
      'rawSchemaId','candidate-import-raw-row','rawSchemaVersion','v1',
      'rawSourceRow',jsonb_build_object('schema','candidate-import-raw-row-v1','sheet',sheet,'row',n,
        'range',coord,'cells',jsonb_build_object('test',token),
        'orderedRawCells',(select jsonb_agg('{}'::jsonb) from generate_series(1,ascii(col)-64))),
      'sourceRowHash',encode(sha256(convert_to(token,'UTF8')),'hex'),
      'normalizationAlgorithmVersion','nfkc-ws-v1','mappingKind',kind,
      'candidateDisposition','ACCEPTED','decisionStatus','FINAL','logicalKeyAlgorithmVersion','v1',
      'logicalKey','me:v1:'||encode(sha256(convert_to(token,'UTF8')),'hex'),
      'logicalKeyComponents',jsonb_build_object('canonicalTuple',jsonb_build_array(token)),
      'subtype',case kind when 'ELEMENT_MAPPING' then jsonb_build_object(
        'targetFhirPath','MedicationRequest.extension['||n||']','sourceSystemRaw','CATO',
        'sourceExpression',token,'cardinalityMin',0,'cardinalityMax',1,'cardinalityMaxUnbounded',false,
        'interfaceType',null,'interfaceName',null,'profileContext',null,'fixedValue',null,
        'transformationRule',null,'sourceBusinessDefinition',null,'cardinalityRaw',null,
        'valuesetBinding',null,'mandatedCodeSystem',null,'irrelevantUnderS2tRaw',null,
        'exampleValue',null,'exceptionHandling',null,'notes',null)
      when 'STATUS_MAPPING_RULE' then jsonb_build_object(
        'sourceStatusValue',token,'targetFhirPath','MedicationRequest.status','targetStatusValue','active',
        'sourceSequence',null,'sourceBusinessDefinition',null,'relatedResourceNote',null,
        'transformationRule',null,'mappingEvidenceStatusRaw',null,'notes',null)
      else jsonb_build_object('guidanceScope','GLOBAL_MAPPING_POLICY',
        'decisionTopic','NO_SOURCE_NO_INFERENCE_AND_CHOICE_HANDLING',
        'guidanceText',token,'guidanceStatusRaw','אושר',
        'targetFhirPathOrScopeRaw','MedicationRequest','decisionTopicRaw',null,'notes',null,'reviewNotes',null) end
    ) order by kind,n) as payload from rows group by batch_no order by batch_no
  loop
    perform s2t_fhir_api._service_stage_candidate_import_batch(req,att,batch.batch_no,
      sha256(convert_to(batch.payload::text,'UTF8')),batch.payload,service_id,gen_random_uuid());
    if not (s2t_fhir_api._service_stage_candidate_import_batch(req,att,batch.batch_no,
      sha256(convert_to(batch.payload::text,'UTF8')),batch.payload,service_id,gen_random_uuid())->>'idempotentReplay')::boolean
    then raise exception '032 exact batch replay changed'; end if;
  end loop;
  begin
    perform s2t_fhir_api._service_complete_candidate_import_validation(req,att,manifest,'[]',summary,fingerprint,
      sha256(convert_to('wrong','UTF8')),32,service_id,gen_random_uuid());
    raise exception '032 digest mismatch was accepted';
  exception when check_violation then
    if sqlerrm not like 'ARTIFACT_PROVENANCE_MISMATCH:%' then raise; end if;
  end;
  begin
    perform s2t_fhir_api._service_complete_candidate_import_validation(req,att,manifest,'[]',summary,fingerprint,
      digest,31,service_id,gen_random_uuid());
    raise exception '032 size mismatch was accepted';
  exception when check_violation then
    if sqlerrm not like 'ARTIFACT_PROVENANCE_MISMATCH:%' then raise; end if;
  end;
  if mode='legacy' then
    -- Construct old-schema completion evidence on this scratch fixture only.
    set local role s2t_fhir_owner;
    perform s2t_fhir._reconcile_candidate_import_artifact_manifest(
      (select r.artifact_id from s2t_fhir.candidate_import_request r where r.candidate_import_request_id=req),manifest);
    insert into s2t_fhir.validation_run(import_run_id,validation_ruleset_id,artifact_id,artifact_digest,
      execution_fingerprint,started_at,completed_at,candidate_count,accepted_count,warning_count,
      error_count,quarantined_count,outcome_value_id,actor_principal_id,initiating_human_principal_id,summary_json)
    select r.import_run_id,rs.validation_ruleset_id,r.artifact_id,digest,fingerprint,
      i.started_at,transaction_timestamp(),293,293,0,0,0,t.reference_value_id,service_id,uploader_id,summary
    from s2t_fhir.candidate_import_request r join s2t_fhir.import_run i using(import_run_id)
    cross join s2t_fhir.validation_ruleset rs cross join s2t_fhir.reference_value t
    join s2t_fhir.reference_domain d on d.reference_domain_id=t.reference_domain_id
    where r.candidate_import_request_id=req and rs.ruleset_code='CATO-MEDICATIONREQUEST-XLSX'
      and rs.version_label='v1' and d.domain_code='VALIDATION_OUTCOME' and t.value_code='PASS'
    returning validation_run_id into strict legacy_validation_id;
    update s2t_fhir.candidate_import_request r set validation_run_id=legacy_validation_id
    where r.candidate_import_request_id=req;
    perform s2t_fhir._transition_candidate_import_request(req,'VALIDATING','READY_TO_PUBLISH',
      'VALIDATION_COMPLETED',service_id,uploader_id,gen_random_uuid(),null,null,'candidate-import-validation',1,
      jsonb_build_object('validationRunId',legacy_validation_id,'outcome','PASS'));
  else
    perform s2t_fhir_api._service_complete_candidate_import_validation(req,att,manifest,'[]',summary,fingerprint,
      digest,32,service_id,gen_random_uuid());
    begin
      perform s2t_fhir_api._service_complete_candidate_import_validation(req,att,manifest,'[]',summary,fingerprint,
        digest,32,service_id,gen_random_uuid());
      raise exception '032 terminal replay did not fail closed';
    exception when check_violation then
      if sqlerrm not like 'COMPLETION_ALREADY_APPLIED:%' then raise; end if;
    end;
  end if;

  set local role authenticated;
  published := s2t_fhir_api.publish_candidate_import(req,null,null,null);
  baseline := (published->>'newCandidateBaselineVersionId')::uuid;
  lifecycle := (published->>'newCandidateLifecycleEventId')::uuid;
  foreach denied_subject in array array[reviewer_subject,uploader_subject,promoter_subject] loop
    perform pg_catalog.set_config('request.jwt.claim.sub',denied_subject::text,true);
    begin
      perform s2t_fhir_api.approve_candidate_for_promotion(baseline,lifecycle,'No approval grant');
      raise exception '032 unrelated capability allowed approval';
    exception when sqlstate 'P3201' then null;
    end;
  end loop;
  perform pg_catalog.set_config('request.jwt.claim.sub',subject::text,true);
  begin
    perform s2t_fhir_api.approve_candidate_for_promotion(baseline,gen_random_uuid(),'Stale');
    raise exception '032 stale Candidate approved';
  exception when sqlstate 'P3202' then null;
  end;
  begin
    perform s2t_fhir_api.approve_candidate_for_promotion(baseline,lifecycle,'Incomplete review');
    raise exception '032 incomplete review approved';
  exception when sqlstate 'P3203' then null;
  end;

  perform pg_catalog.set_config('request.jwt.claim.sub',reviewer_subject::text,true);
  review_session_id := s2t_fhir_api.start_authenticated_candidate_review_session(baseline,lifecycle,'032',null);
  set local role s2t_fhir_owner;
  -- Bulk fixture setup uses the authoritative Candidate projection and the
  -- normal review event integrity triggers.
  insert into s2t_fhir.mapping_review_event (baseline_version_id,mapping_record_id,review_session_id,
    review_target_lifecycle_event_id,review_status_value_id,occurred_at,actor_principal_id)
  select baseline,n.mapping_record_id,review_session_id,lifecycle,k.reference_value_id,transaction_timestamp(),reviewer_id
  from s2t_fhir_api._candidate_mapping_nodes(baseline,lifecycle) n
  cross join s2t_fhir.reference_value k
  join s2t_fhir.reference_domain d using(reference_domain_id)
  where d.domain_code='REVIEW_STATUS' and k.value_code='REVIEWED';
  if not found then raise exception '032 fixture has no reviewable mapping nodes'; end if;
  set local role authenticated;

  perform pg_catalog.set_config('request.jwt.claim.sub',subject::text,true);
  begin
    perform s2t_fhir_api.approve_candidate_for_promotion(baseline,lifecycle,'Open review');
    raise exception '032 open review approved';
  exception when sqlstate 'P3203' then null;
  end;
  perform pg_catalog.set_config('request.jwt.claim.sub',reviewer_subject::text,true);
  perform s2t_fhir_api.end_authenticated_candidate_review_session(baseline,lifecycle,review_session_id);

  perform pg_catalog.set_config('request.jwt.claim.sub',subject::text,true);
  if mode<>'standard' then
    expected_failure := case mode when 'legacy' then 'P3204' else 'P3205' end;
    begin
      perform s2t_fhir_api.approve_candidate_for_promotion(baseline,lifecycle,'032 negative evidence');
      raise exception '032 unproven provenance approved';
    exception when sqlstate 'P3204' or sqlstate 'P3205' then
      get stacked diagnostics actual_failure=returned_sqlstate;
      if actual_failure<>expected_failure then raise; end if;
    end;
    set local role s2t_fhir_owner;
    if exists (select 1 from s2t_fhir.governance_item i where i.baseline_version_id=baseline)
       or exists (select 1 from s2t_fhir.release_gate_evaluation g where g.baseline_version_id=baseline)
    then raise exception '032 unproven provenance left partial writes'; end if;
    execute format('prepare test_032_pass as select %L::text as tested_case',mode);
    return;
  end if;

  -- Roll back deliberately unsupported configuration and forked item evidence.
  set local role s2t_fhir_owner;
  fixture_gate_definition := s2t_fhir._candidate_approval_gate_definition();
  begin
    insert into s2t_fhir.release_gate_requirement(release_gate_definition_id,requirement_code,
      sequence_number,is_blocking,description)
    values(fixture_gate_definition,'T032_UNSUPPORTED',500,true,'032 negative fixture only');
    set local role authenticated;
    perform s2t_fhir_api.approve_candidate_for_promotion(baseline,lifecycle,'Unsupported gate');
    raise exception '032 unsupported gate condition passed';
  exception when sqlstate 'P3206' then null;
  end;
  begin
    insert into s2t_fhir.governance_item(baseline_version_id,item_code,classification_value_id,title,created_by_principal_id)
    select baseline,'CANDIDATE_RELEASE_APPROVAL',v.reference_value_id,'032 ambiguous fixture',human_id
    from s2t_fhir.reference_value v join s2t_fhir.reference_domain d using(reference_domain_id)
    where d.domain_code='GOVERNANCE_CLASSIFICATION' and v.value_code='GOVERNANCE_DECISION'
    returning governance_item_id into strict fixture_item;
    insert into s2t_fhir.governance_action(governance_item_id,action_type_value_id,occurred_at,
      actor_principal_id,initiating_human_principal_id,rationale)
    select fixture_item,v.reference_value_id,transaction_timestamp(),human_id,human_id,'032 fork '||n
    from s2t_fhir.reference_value v join s2t_fhir.reference_domain d using(reference_domain_id)
    cross join generate_series(1,2) n
    where d.domain_code='GOVERNANCE_ACTION_TYPE' and v.value_code='PROPOSED';
    set local role authenticated;
    perform s2t_fhir_api.approve_candidate_for_promotion(baseline,lifecycle,'Ambiguous governance');
    raise exception '032 ambiguous governance passed';
  exception when sqlstate 'P3207' then null;
  end;
  begin
    -- Force the existing gate view to hide the pinned run. Approval must
    -- unwind its item/action/gate writes when its final projection check fails.
    insert into s2t_fhir.validation_run (import_run_id,validation_ruleset_id,artifact_id,artifact_digest,
      execution_fingerprint,started_at,completed_at,candidate_count,accepted_count,warning_count,
      error_count,quarantined_count,outcome_value_id,actor_principal_id,initiating_human_principal_id)
    select v.import_run_id,v.validation_ruleset_id,v.artifact_id,v.artifact_digest,
      sha256(convert_to('032 higher ranking validation','UTF8')),v.started_at,v.completed_at+interval '1 second',
      v.candidate_count,v.accepted_count,v.warning_count,v.error_count,v.quarantined_count,
      v.outcome_value_id,v.actor_principal_id,v.initiating_human_principal_id
    from s2t_fhir.validation_run v join s2t_fhir.candidate_import_request r using(validation_run_id)
    where r.candidate_import_request_id=req;
    set local role authenticated;
    perform s2t_fhir_api.approve_candidate_for_promotion(baseline,lifecycle,'Hidden pinned gate');
    raise exception '032 projected gate conflict passed';
  exception when sqlstate 'P3207' then null;
  end;
  if exists (select 1 from s2t_fhir.governance_item i where i.baseline_version_id=baseline)
     or exists (select 1 from s2t_fhir.release_gate_evaluation g where g.baseline_version_id=baseline)
  then raise exception '032 rejected operations left partial evidence'; end if;
  set local role authenticated;
  state := s2t_fhir_api.get_candidate_approval_state(baseline,lifecycle);
  if state->>'canApproveCandidate' is distinct from 'true' or state->>'provenanceReady' is distinct from 'true'
     or state->'blockers' is distinct from '[]'::jsonb then
    raise exception '032 approval readiness mismatch: %',state;
  end if;
  approval := s2t_fhir_api.approve_candidate_for_promotion(baseline,lifecycle,'032 verified synthetic evidence');
  replay := s2t_fhir_api.approve_candidate_for_promotion(baseline,lifecycle,'032 verified synthetic evidence');
  state := s2t_fhir_api.get_candidate_approval_state(baseline,lifecycle);
  if approval->>'reusedExistingEvidence' is distinct from 'false'
     or replay->>'reusedExistingEvidence' is distinct from 'true'
     or approval->>'releaseGateEvaluationId' is distinct from replay->>'releaseGateEvaluationId'
     or approval->>'governanceActionId' is distinct from replay->>'governanceActionId'
     or state#>>'{approval,releaseGateEvaluationId}' is distinct from approval->>'releaseGateEvaluationId'
  then raise exception '032 replay or reconciliation returned a different result'; end if;
  begin
    perform s2t_fhir_api.approve_candidate_for_promotion(baseline,lifecycle,'Different decision');
    raise exception '032 changed operation was silently replayed';
  exception when sqlstate 'P3207' then null;
  end;

  perform pg_catalog.set_config('request.jwt.claim.sub',promoter_subject::text,true);
  state := s2t_fhir_api.get_candidate_promotion_confirmation('medication-request-cato');
  if state#>>'{readiness,ready}' is distinct from 'true'
     or state#>>'{expected,releaseGateEvaluationId}' is distinct from approval->>'releaseGateEvaluationId'
     or state#>>'{candidate,lifecycleEventId}' is distinct from lifecycle::text
     or state->'active' is distinct from 'null'::jsonb
  then raise exception '032 existing 031 confirmation mismatch: %',state; end if;
  set local role s2t_fhir_owner;
  set constraints all immediate;
  if (select count(*) from s2t_fhir.baseline_lifecycle_event e where e.baseline_version_id=baseline)<>1
     or exists (select 1 from s2t_fhir.baseline_activation_context a where a.baseline_version_id=baseline)
     or (select count(*) from s2t_fhir.governance_action a join s2t_fhir.governance_item gi using(governance_item_id)
         where gi.baseline_version_id=baseline)<>1
     or (select count(*) from s2t_fhir.release_gate_evaluation g where g.baseline_version_id=baseline)<>1
     or (select count(*) from s2t_fhir.candidate_import_request_event e where e.candidate_import_request_id=req
         and e.event_code='VALIDATION_COMPLETED' and e.detail_schema_version=2
         and e.detail_json->'provenanceReceipt' is not null)<>1
  then raise exception '032 approval leaked or duplicated governed evidence'; end if;
  prepare test_032_pass as select 'PASS' as runtime;
end
$runtime$;
rollback;

do $restore$
begin
  if not exists(select 1 from pg_catalog.pg_prepared_statements where name='test_032_pass')
     or exists (select 1 from s2t_fhir.baseline_series where baseline_series_id='03200000-0000-4000-8000-000000000001')
     or exists (select 1 from s2t_fhir.candidate_import_request where version_label='T032-RUNTIME')
     or exists (select 1 from s2t_fhir.principal where display_name='032 synthetic principal')
     or exists (select 1 from s2t_fhir.artifact
                where sha256_digest=sha256(convert_to('032 synthetic observed bytes','UTF8')))
  then raise exception '032 runtime or rollback restoration failed'; end if;
  deallocate test_032_pass;
end
$restore$;
select 'PASS' as runtime_and_rollback_result;
