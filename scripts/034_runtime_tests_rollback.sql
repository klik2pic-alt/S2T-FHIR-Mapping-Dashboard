-- Scratch database only. Fixture setup follows the 032 rollback import path.
-- Use a fresh connection for each mode. Set s2t_fhir.test034_case = 'unsupported'
-- in a separate statement to run the unsupported-source negative case.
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
  series_id uuid := '03400000-0000-4000-8000-000000000001';
  subject uuid := pg_catalog.gen_random_uuid();
  reviewer_subject uuid := pg_catalog.gen_random_uuid();
  uploader_subject uuid := pg_catalog.gen_random_uuid();
  promoter_subject uuid := pg_catalog.gen_random_uuid();
  req uuid;
  att uuid := pg_catalog.gen_random_uuid();
  digest bytea := pg_catalog.sha256(pg_catalog.convert_to('034 synthetic observed bytes','UTF8'));
  fingerprint bytea := pg_catalog.sha256(pg_catalog.convert_to('034 synthetic fingerprint','UTF8'));
  configuration bytea := pg_catalog.decode('784dcb2eb8c59b2248e23af510602d483126004f4745b6c7e230cc3f23373c7d','hex');
  summary jsonb := '{"candidateCount":293,"acceptedCount":293,"warningCount":0,"errorCount":0,"quarantinedCount":0}';
  manifest jsonb;
  batch record;
  published jsonb;
  approval jsonb;
  state jsonb;
  baseline uuid;
  lifecycle uuid;
  review_session_id uuid;
  mode text := coalesce(nullif(current_setting('s2t_fhir.test034_case',true),''),'standard');
  doc jsonb;
  active_doc jsonb;
  reviewed_node text;
  total bigint;
  omitted bigint;
  parent_profile_absent boolean;
  assigned_exact boolean;
  before_validation text;
  fault record;
  baseline_import_run uuid;
  leaf_path text := 'MedicationRequest.extension[2]';
begin
  if exists (select 1 from pg_catalog.pg_prepared_statements where name='test_034_pass') then
    deallocate test_034_pass;
  end if;
  if mode not in ('standard','unsupported') then raise exception '034 unknown test case'; end if;
  if exists (select 1 from s2t_fhir.baseline_series where source_system='CATO' and fhir_resource='MedicationRequest')
  then raise exception '034 runtime requires a scratch database with no retained CATO series'; end if;

  insert into s2t_fhir.baseline_series(baseline_series_id,source_system,fhir_resource,baseline_type_value_id)
  select series_id,'CATO','MedicationRequest',v.reference_value_id
  from s2t_fhir.reference_value v join s2t_fhir.reference_domain d using(reference_domain_id)
  where d.domain_code='BASELINE_TYPE' and v.value_code='HUMAN_WORKING_DRAFT';
  insert into s2t_fhir.principal(principal_id,principal_kind_value_id,external_issuer,external_subject,display_name)
  select t.id,v.reference_value_id,t.issuer,t.sub,'034 synthetic principal'
  from (values (human_id,'HUMAN','supabase-auth',subject::text),
               (reviewer_id,'HUMAN','supabase-auth',reviewer_subject::text),
               (uploader_id,'HUMAN','supabase-auth',uploader_subject::text),
               (promoter_id,'HUMAN','supabase-auth',promoter_subject::text),
               (service_id,'SERVICE','034-fixture','service')) t(id,kind,issuer,sub)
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
    'medication-request-cato','T034-RUNTIME','T034-original.xlsx',32,pg_catalog.gen_random_uuid(),null,null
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
      ('S2T MedicationRequestCato','ELEMENT_MAPPING','Q',2,239),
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
        'targetFhirPath',case when n=3 then leaf_path||'.value' else 'MedicationRequest.extension['||n||']' end,
        'sourceSystemRaw','CATO',
        'sourceExpression',token,'cardinalityMin',0,'cardinalityMax',1,'cardinalityMaxUnbounded',false,
        'interfaceType',null,'interfaceName',null,'profileContext',case
          when n=2 and mode='unsupported' then 'unsupported'
          when n=3 then ''
          when n=4 then E' 	'
          when n=5 then 'IL CORE'
          when n=6 then 'HDP'
          when n=7 then 'LOCAL'
          when n=8 then 'Ext: Medication Regimen HDP'
        end,'fixedValue',null,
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
  end loop;

  perform s2t_fhir_api._service_complete_candidate_import_validation(req,att,manifest,'[]',summary,fingerprint,
    digest,32,service_id,gen_random_uuid());
  set local role authenticated;
  published := s2t_fhir_api.publish_candidate_import(req,null,null,null);
  baseline := (published->>'newCandidateBaselineVersionId')::uuid;
  lifecycle := (published->>'newCandidateLifecycleEventId')::uuid;

  if has_function_privilege('anon', 's2t_fhir_api.get_candidate_medication_request_cato(uuid,uuid)', 'EXECUTE')
     or has_function_privilege('service_role', 's2t_fhir_api.get_candidate_medication_request_cato(uuid,uuid)', 'EXECUTE')
     or not has_function_privilege('authenticated', 's2t_fhir_api.get_candidate_medication_request_cato(uuid,uuid)', 'EXECUTE')
     or not has_function_privilege('anon', 's2t_fhir_api.get_active_medication_request_cato()', 'EXECUTE') then
    raise exception '034 reader permissions changed';
  end if;
  perform set_config('request.jwt.claim.sub', '', true);
  begin
    perform s2t_fhir_api.get_candidate_medication_request_cato(baseline,lifecycle);
    raise exception '034 Candidate accepted a missing authenticated principal';
  exception when insufficient_privilege then null;
  end;
  perform set_config('request.jwt.claim.sub',reviewer_subject::text,true);
  begin
    perform s2t_fhir_api.get_candidate_medication_request_cato(baseline,gen_random_uuid());
    raise exception '034 Candidate accepted a stale lifecycle event';
  exception when serialization_failure then null;
  end;

  if mode='unsupported' then
    begin
      perform s2t_fhir_api.get_candidate_medication_request_cato(baseline,lifecycle);
      raise exception '034 unsupported source was accepted';
    exception when check_violation then
      if sqlerrm <> 'candidate governed mapping set failed UI contract validation' then raise; end if;
    end;
    prepare test_034_pass as select 'unsupported source rejected' as coverage;
    return;
  end if;

  doc := s2t_fhir_api.get_candidate_medication_request_cato(baseline,lifecycle);
  with recursive nodes(node) as (
    select root.node from jsonb_array_elements(doc->'sections') section(value)
    cross join lateral jsonb_array_elements(section.value->'elements') root(node)
    union all
    select child.node from nodes parent
    cross join lateral jsonb_array_elements(coalesce(parent.node->'children','[]'::jsonb)) child(node)
  )
  select count(*),count(*) filter (where not (node ? 'profile')),
    bool_or(node->>'targetElement'=leaf_path and not (node ? 'profile')
      and node#>>'{children,0,targetElement}'=leaf_path||'.value' and not ((node#>'{children,0}') ? 'profile')),
    count(*) filter (where (node->>'targetElement',node->>'profile') in (
      ('MedicationRequest.extension[5]','IL CORE'),('MedicationRequest.extension[6]','HDP'),
      ('MedicationRequest.extension[7]','LOCAL'),('MedicationRequest.extension[8]','HDP')))=4
      and count(*) filter (where node->>'targetElement' in ('MedicationRequest','MedicationRequest.status')
        and node->>'profile'='LOCAL')=55,
    min(node->>'id') filter (where node->>'targetElement'=leaf_path)
  into total,omitted,parent_profile_absent,assigned_exact,reviewed_node from nodes;
  if total<>293 or omitted<>234 or parent_profile_absent is not true
     or assigned_exact is not true or reviewed_node is null then
    raise exception '034 mixed profile or hierarchy mismatch: % / % / % / %',
      total,omitted,parent_profile_absent,assigned_exact;
  end if;

  -- Inject faults between projection and validation in a subtransaction.
  -- Each case rolls back its temporary replacement of the reader.
  for fault in select * from (values
    ('explicit null', 'jsonb_set(v_nodes, ''{0,_payload,profile}'', ''null''::jsonb)', false),
    ('empty property', 'jsonb_set(v_nodes, ''{0,_payload,profile}'', ''""''::jsonb)', false),
    ('inferred LOCAL', 'jsonb_set(v_nodes, ''{0,_payload,profile}'', ''"LOCAL"''::jsonb)', false),
    ('unsupported property', 'jsonb_set(v_nodes, ''{3,_payload,profile}'', ''"unsupported"''::jsonb)', false),
    ('missing assigned property', 'v_nodes #- ''{3,_payload,profile}''', false),
    ('invalid node ID', 'jsonb_set(v_nodes, ''{0,_nodeId}'', ''"wrong"''::jsonb)', false),
    ('missing non-profile key', 'v_nodes #- ''{0,_payload,cardinality}''', false),
    ('invalid target', 'jsonb_set(v_nodes, ''{0,_targetValid}'', ''false''::jsonb)', false),
    ('invalid provenance', 'v_nodes #- ''{0,_payload,provenance,artifactSha256}''', false),
    ('duplicate path', 'jsonb_set(v_nodes, ''{1,_comparisonPath}'', v_nodes#>''{0,_comparisonPath}'')', false),
    ('orphaned hierarchy', 'jsonb_set(v_nodes, ''{1,_parentMappingKey}'', ''"missing-parent"''::jsonb)', true)
  ) cases(label,expr,hierarchy)
  loop
    begin
      set local role s2t_fhir_owner;
      select pg_get_functiondef('s2t_fhir_api.get_candidate_medication_request_cato(uuid,uuid)'::regprocedure)
        into before_validation;
      if (length(before_validation)-length(replace(before_validation,E'\n  select\n    count(*),','')))
         <> length(E'\n  select\n    count(*),') then
        raise exception '034 Candidate fault injection anchor drifted';
      end if;
      execute replace(before_validation,E'\n  select\n    count(*),',
        format(E'\n  v_nodes := %s;\n  select\n    count(*),',fault.expr));
      set local role authenticated;
      begin
        perform s2t_fhir_api.get_candidate_medication_request_cato(baseline,lifecycle);
        raise exception '034 Candidate accepted fault %', fault.label;
      exception when check_violation then
        if sqlerrm <> (case when fault.hierarchy then 'candidate governed mapping hierarchy is incomplete'
          else 'candidate governed mapping set failed UI contract validation' end) then raise; end if;
      end;
      raise exception using errcode='P0340',message='restore reader';
    exception when sqlstate 'P0340' then null;
    end;
  end loop;

  review_session_id := s2t_fhir_api.start_authenticated_candidate_review_session(baseline,lifecycle,'034',null);
  perform s2t_fhir_api.mark_authenticated_candidate_mapping_reviewed(baseline,lifecycle,
    reviewed_node,review_session_id,'Scratch profile-less row');
  if not exists (
    select 1 from s2t_fhir_api.get_candidate_mapping_review_status(baseline,lifecycle)
    where node_id=reviewed_node and review_status='REVIEWED'
  ) then raise exception '034 profile-less row review did not persist inside rollback'; end if;
  perform set_config('request.jwt.claim.sub',subject::text,true);
  state := s2t_fhir_api.get_candidate_approval_state(baseline,lifecycle);
  if state->>'provenanceReady' is distinct from 'true'
     or not coalesce((state->'blockers') ? 'APPROVAL_REVIEW_INCOMPLETE',false) then
    raise exception '034 approval preconditions changed: %',state;
  end if;

  -- Complete only the synthetic scratch fixture to exercise the real ACTIVE read.
  set local role s2t_fhir_owner;
  insert into s2t_fhir.mapping_review_event (baseline_version_id,mapping_record_id,review_session_id,
    review_target_lifecycle_event_id,review_status_value_id,occurred_at,actor_principal_id)
  select baseline,n.mapping_record_id,review_session_id,lifecycle,k.reference_value_id,transaction_timestamp(),reviewer_id
  from s2t_fhir_api._candidate_mapping_nodes(baseline,lifecycle) n
  cross join s2t_fhir.reference_value k
  join s2t_fhir.reference_domain d using(reference_domain_id)
  where d.domain_code='REVIEW_STATUS' and k.value_code='REVIEWED' and n.node_id<>reviewed_node;
  select r.import_run_id into strict baseline_import_run
  from s2t_fhir.candidate_import_request r where r.candidate_import_request_id=req;
  set local role authenticated;
  perform set_config('request.jwt.claim.sub',reviewer_subject::text,true);
  perform s2t_fhir_api.end_authenticated_candidate_review_session(baseline,lifecycle,review_session_id);
  perform set_config('request.jwt.claim.sub',subject::text,true);
  approval := s2t_fhir_api.approve_candidate_for_promotion(baseline,lifecycle,'034 scratch evidence');
  perform set_config('request.jwt.claim.sub',promoter_subject::text,true);
  -- Publish checks constraints immediately. Promotion inserts the activation
  -- context before its lifecycle event, so restore the deferred constraint mode.
  set constraints all deferred;
  perform s2t_fhir_api.promote_candidate_baseline(baseline,lifecycle,baseline_import_run,
    (approval->>'releaseGateEvaluationId')::uuid,null,null,transaction_timestamp(),null);
  set local role anon;
  active_doc := s2t_fhir_api.get_active_medication_request_cato();
  if active_doc->'sections' is distinct from doc->'sections' then
    raise exception '034 ACTIVE changed profile values, node content or hierarchy';
  end if;

  begin
    set local role s2t_fhir_owner;
    select pg_get_functiondef('s2t_fhir_api.get_active_medication_request_cato()'::regprocedure)
      into before_validation;
    if position(E'\n  select\n    count(*),' in before_validation)=0 then
      raise exception '034 ACTIVE fault injection anchor drifted';
    end if;
    execute replace(before_validation,E'\n  select\n    count(*),',
      E'\n  nodes := nodes - 0;\n  select\n    count(*),');
    set local role anon;
    if s2t_fhir_api.get_active_medication_request_cato() is not null then
      raise exception '034 ACTIVE accepted-count mismatch was accepted';
    end if;
    raise exception using errcode='P0340',message='restore reader';
  exception when sqlstate 'P0340' then null;
  end;
  set local role s2t_fhir_owner;
  set constraints all immediate;
  prepare test_034_pass as select 'mixed profiles, Candidate, review and ACTIVE' as coverage;
end
$runtime$;
rollback;

do $restore$
begin
  if not exists(select 1 from pg_catalog.pg_prepared_statements where name='test_034_pass')
     or exists(select 1 from s2t_fhir.baseline_series where baseline_series_id='03400000-0000-4000-8000-000000000001')
     or exists(select 1 from s2t_fhir.candidate_import_request where version_label='T034-RUNTIME')
     or exists(select 1 from s2t_fhir.principal where display_name='034 synthetic principal')
  then raise exception '034 runtime or rollback restoration failed'; end if;
end
$restore$;
execute test_034_pass;
deallocate test_034_pass;
