-- Optional profile on the governed ACTIVE and Candidate CATO mapping reads.
-- Keep exact source profile normalization and omit unassigned profiles from JSON.
begin;
set local role s2t_fhir_owner;

do $precondition$
begin
  -- Refuse to create a new RPC with default permissions if a predecessor is missing.
  if pg_catalog.to_regprocedure('s2t_fhir_api.get_active_medication_request_cato()') is null
     or pg_catalog.to_regprocedure('s2t_fhir_api.get_candidate_medication_request_cato(uuid,uuid)') is null then
    raise exception '034 requires both existing CATO mapping readers' using errcode = '55000';
  end if;
end
$precondition$;

create or replace function s2t_fhir_api.get_active_medication_request_cato()
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, s2t_fhir_api
as $function$
declare
  ctx record;
  context_count bigint;
  nodes jsonb;
  node_count bigint;
  distinct_id_count bigint;
  invalid_count bigint;
  duplicate_path_count bigint;
  section_element jsonb;
  section_status jsonb;
  section_guidance jsonb;
  represented_count bigint;
begin
  select count(*) into context_count
  from s2t_fhir_api._active_release_context c
  where c.source_system = 'CATO'
    and c.fhir_resource = 'MedicationRequest';

  if context_count <> 1 then
    return null;
  end if;

  select * into strict ctx
  from s2t_fhir_api._active_release_context c
  where c.source_system = 'CATO'
    and c.fhir_resource = 'MedicationRequest';

  -- This is the only reference to _lovable_mapping_node in the RPC.  It
  -- materializes the eligible governed set and its exact external payload once.
  select coalesce(jsonb_agg(jsonb_build_object(
    '_mappingKey', n.mapping_key,
    '_parentMappingKey', n.parent_mapping_key,
    '_sectionId', n.section_id,
    '_sheetOrder', n.sheet_order,
    '_sourceRow', n.source_row,
    '_sourceCellRange', n.source_cell_range,
    '_nodeId', n.node_id,
    '_mappingKind', n.mapping_kind,
    '_comparisonPath', n.comparison_path,
    '_sourceProfileMissing', n.mapping_kind = 'ELEMENT_MAPPING'
      and (n.profile_context is null or n.profile_context ~ '^[[:space:]]*$'),
    '_profile', n.ui_profile,
    '_status', n.ui_status,
    -- 015: original governed decision status, captured for fail-closed validation.
    '_decisionStatus', n.decision_status,
    '_targetValid', case
      when n.mapping_kind in ('ELEMENT_MAPPING', 'STATUS_MAPPING_RULE') then n.target_fhir_path is not null
      when n.mapping_kind = 'GOVERNANCE_GUIDANCE' then
        nullif(btrim(coalesce(n.target_fhir_path_or_scope_raw, n.guidance_scope)), '') is not null
      else false
    end,
    '_payload', jsonb_strip_nulls(jsonb_build_object(
      'id', n.node_id,
      'targetElement', case
        when n.mapping_kind in ('ELEMENT_MAPPING', 'STATUS_MAPPING_RULE') then n.target_fhir_path
        else coalesce(nullif(btrim(n.target_fhir_path_or_scope_raw), ''), n.guidance_scope)
      end,
      'cardinality', case when n.mapping_kind = 'ELEMENT_MAPPING' then coalesce(n.cardinality_raw, '') else '' end,
      'profile', n.ui_profile,
      'sourceSystem', coalesce(nullif(btrim(n.source_system_raw), ''), n.source_system),
      'sourceField', case
        when n.mapping_kind = 'ELEMENT_MAPPING' then n.source_expression
        when n.mapping_kind = 'STATUS_MAPPING_RULE' then n.source_status_value
        else coalesce(nullif(btrim(n.decision_topic_raw), ''), n.decision_topic)
      end,
      'fixedValue', case
        when n.mapping_kind = 'ELEMENT_MAPPING' then n.fixed_value
        when n.mapping_kind = 'STATUS_MAPPING_RULE' then n.target_status_value
      end,
      'transformation', case
        when n.mapping_kind = 'ELEMENT_MAPPING' then n.transformation_rule
        when n.mapping_kind = 'STATUS_MAPPING_RULE' then n.status_transformation_rule
        else n.guidance_text
      end,
      'description', case
        when n.mapping_kind = 'ELEMENT_MAPPING' then n.source_business_definition
        when n.mapping_kind = 'STATUS_MAPPING_RULE' then n.status_source_business_definition
        else n.guidance_text
      end,
      'bindingValueSet', case when n.mapping_kind = 'ELEMENT_MAPPING' then n.valueset_binding end,
      'notes', case
        when n.mapping_kind = 'ELEMENT_MAPPING' then n.notes
        when n.mapping_kind = 'STATUS_MAPPING_RULE' then n.status_notes
        else n.guidance_notes
      end,
      'status', n.ui_status,
      -- 015: additive contract field; original governed value, not derived from ui_status.
      'decisionStatus', n.decision_status,
      -- 016: read-only row provenance from this already-loaded governed node.
      'provenance', jsonb_build_object(
        'baselineCode', n.baseline_code,
        'versionLabel', n.version_label,
        'artifactFilename', n.workbook_filename,
        'artifactSha256', n.workbook_sha256,
        'sourceSheet', n.source_sheet,
        'sourceRow', n.source_row,
        'sourceCellRange', n.source_cell_range
      )
    ))
  ) order by n.sheet_order, n.source_row, n.source_cell_range, n.node_id), '[]'::jsonb)
  into nodes
  from s2t_fhir_api._lovable_mapping_node n
  where n.baseline_code = ctx.baseline_code;

  select
    count(*),
    count(distinct item.value ->> '_nodeId'),
    count(*) filter (where
      item.value ->> '_sectionId' is null
      or item.value ->> '_nodeId' is null
      or (item.value ->> '_nodeId') !~ '^map-v[0-9]+-[0-9a-f]{64}$'
      or case when (item.value ->> '_sourceProfileMissing')::boolean then
           item.value ->> '_profile' is not null or (item.value -> '_payload') ? 'profile'
         else
           (item.value ->> '_profile' in ('IL CORE', 'HDP', 'LOCAL')) is not true
           or (item.value #> '{_payload,profile}') is distinct from pg_catalog.to_jsonb(item.value ->> '_profile')
         end
      or item.value ->> '_status' is null
      or item.value ->> '_status' not in ('mapped', 'fixed', 'pending', 'unmapped', 'structural')
      or coalesce((item.value ->> '_targetValid')::boolean, false) is not true
      -- 015: fail closed on missing or unknown governed decision status.
      or item.value ->> '_decisionStatus' is null
      or item.value ->> '_decisionStatus' not in ('FINAL', 'WIP', 'OPEN', 'DO NOT MAP', 'N/A')
      -- 015: every external payload must carry the required contract keys.
      or not ((item.value -> '_payload') ?& array['id', 'targetElement', 'cardinality', 'status', 'decisionStatus'])
      or (item.value #>> '{_payload,decisionStatus}') is distinct from (item.value ->> '_decisionStatus')
      -- 016: every included node must carry complete, valid row provenance.
      or jsonb_typeof(item.value #> '{_payload,provenance}') is distinct from 'object'
      or nullif(btrim(item.value #>> '{_payload,provenance,baselineCode}'), '') is null
      or nullif(btrim(item.value #>> '{_payload,provenance,versionLabel}'), '') is null
      or nullif(btrim(item.value #>> '{_payload,provenance,artifactFilename}'), '') is null
      or coalesce(item.value #>> '{_payload,provenance,artifactSha256}', '') !~ '^[0-9a-fA-F]{64}$'
      or nullif(btrim(item.value #>> '{_payload,provenance,sourceSheet}'), '') is null
      or case
           when jsonb_typeof(item.value #> '{_payload,provenance,sourceRow}') = 'number'
             and (item.value #>> '{_payload,provenance,sourceRow}') ~ '^[0-9]+$'
           then (item.value #>> '{_payload,provenance,sourceRow}')::numeric <= 0
           else true
         end
      or nullif(btrim(item.value #>> '{_payload,provenance,sourceCellRange}'), '') is null
    )
  into node_count, distinct_id_count, invalid_count
  from jsonb_array_elements(nodes) item(value);

  select count(*) into duplicate_path_count
  from (
    select item.value ->> '_comparisonPath'
    from jsonb_array_elements(nodes) item(value)
    where item.value ->> '_mappingKind' = 'ELEMENT_MAPPING'
    group by item.value ->> '_comparisonPath'
    having count(*) > 1
  ) duplicates;

  if node_count <> ctx.accepted_count
     or node_count <> distinct_id_count
     or invalid_count <> 0
     or duplicate_path_count <> 0 then
    return null;
  end if;

  section_element := s2t_fhir_api._build_lovable_children_from_nodes(
    nodes, 'medication-request-cato--element-mapping', null
  );
  section_status := s2t_fhir_api._build_lovable_children_from_nodes(
    nodes, 'medication-request-cato--status-mapping-rule', null
  );
  section_guidance := s2t_fhir_api._build_lovable_children_from_nodes(
    nodes, 'medication-request-cato--governance-guidance', null
  );

  with recursive represented(node) as (
    select value
    from jsonb_array_elements(section_element || section_status || section_guidance)
    union all
    select child.value
    from represented parent
    cross join lateral jsonb_array_elements(coalesce(parent.node -> 'children', '[]'::jsonb)) child
  )
  select count(*) into represented_count from represented;

  if represented_count <> node_count then
    return null;
  end if;

  return jsonb_build_object(
    'id', 'medication-request-cato',
    'label', 'CATO MedicationRequest',
    'description', 'Governed ACTIVE CATO to FHIR MedicationRequest mapping',
    'icon', 'pill',
    'sections', jsonb_build_array(
      jsonb_build_object(
        'id', 'medication-request-cato--element-mapping',
        'label', 'Element mappings',
        'icon', 'list-tree',
        'description', 'Governed element mappings',
        'elements', section_element
      ),
      jsonb_build_object(
        'id', 'medication-request-cato--status-mapping-rule',
        'label', 'Status mapping rules',
        'icon', 'workflow',
        'description', 'Governed status translation rules',
        'elements', section_status
      ),
      jsonb_build_object(
        'id', 'medication-request-cato--governance-guidance',
        'label', 'Governance guidance',
        'icon', 'book-open',
        'description', 'Governed mapping guidance and decisions',
        'elements', section_guidance
      )
    ),
    'crossReferences', '[]'::jsonb
  );
end
$function$;

create or replace function s2t_fhir_api.get_candidate_medication_request_cato(
  p_baseline_version_id uuid,
  p_expected_candidate_lifecycle_event_id uuid
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_actor_id uuid;
  v_context s2t_fhir.baseline_candidate_context%rowtype;
  v_baseline_code text;
  v_source_system text;
  v_fhir_resource text;
  v_nodes jsonb;
  v_node_count bigint;
  v_distinct_id_count bigint;
  v_invalid_count bigint;
  v_duplicate_path_count bigint;
  v_section_element jsonb;
  v_section_status jsonb;
  v_section_guidance jsonb;
  v_represented_count bigint;
begin
  v_actor_id := s2t_fhir_api._require_authenticated_review_principal();
  v_context := s2t_fhir._require_current_candidate_context(
    p_baseline_version_id,
    p_expected_candidate_lifecycle_event_id
  );

  select bv.baseline_code, bs.source_system, bs.fhir_resource
    into v_baseline_code, v_source_system, v_fhir_resource
  from s2t_fhir.baseline_version bv
  join s2t_fhir.baseline_series bs
    on bs.baseline_series_id = bv.baseline_series_id
  where bv.baseline_version_id = v_context.baseline_version_id;

  if v_source_system <> 'CATO' or v_fhir_resource <> 'MedicationRequest' then
    raise exception 'candidate baseline is not the CATO MedicationRequest mapping context'
      using errcode = '22023';
  end if;

  select coalesce(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
    '_mappingKey', n.mapping_key,
    '_parentMappingKey', n.parent_mapping_key,
    '_sectionId', n.section_id,
    '_sheetOrder', n.sheet_order,
    '_sourceRow', n.source_row,
    '_sourceCellRange', n.source_cell_range,
    '_nodeId', n.node_id,
    '_mappingKind', n.mapping_kind,
    '_comparisonPath', n.comparison_path,
    '_sourceProfileMissing', n.mapping_kind = 'ELEMENT_MAPPING'
      and em.mapping_record_id is not null
      and (em.profile_context is null or em.profile_context ~ '^[[:space:]]*$'),
    '_profile', n.ui_profile,
    '_status', n.ui_status,
    '_decisionStatus', n.decision_status,
    '_targetValid', n.target_valid,
    '_payload', n.payload
  ) order by n.sheet_order, n.source_row, n.source_cell_range, n.node_id), '[]'::jsonb)
    into v_nodes
  from s2t_fhir_api._candidate_mapping_nodes(
    p_baseline_version_id,
    p_expected_candidate_lifecycle_event_id
  ) n
  left join s2t_fhir.element_mapping em on em.mapping_record_id = n.mapping_record_id;

  select
    count(*),
    count(distinct item.value ->> '_nodeId'),
    count(*) filter (where
      item.value ->> '_sectionId' is null
      or item.value ->> '_nodeId' is null
      or (item.value ->> '_nodeId') !~ '^map-v[0-9]+-[0-9a-f]{64}$'
      or case when (item.value ->> '_sourceProfileMissing')::boolean then
           item.value ->> '_profile' is not null or (item.value -> '_payload') ? 'profile'
         else
           (item.value ->> '_profile' in ('IL CORE', 'HDP', 'LOCAL')) is not true
           or (item.value #> '{_payload,profile}') is distinct from pg_catalog.to_jsonb(item.value ->> '_profile')
         end
      or item.value ->> '_status' not in ('mapped', 'fixed', 'pending', 'unmapped', 'structural')
      or item.value ->> '_decisionStatus' not in ('FINAL', 'WIP', 'OPEN', 'DO NOT MAP', 'N/A')
      or coalesce((item.value ->> '_targetValid')::boolean, false) is not true
      or not ((item.value -> '_payload') ?&
        array['id', 'targetElement', 'cardinality', 'status', 'decisionStatus'])
      or (item.value #>> '{_payload,decisionStatus}') is distinct from
         (item.value ->> '_decisionStatus')
      or pg_catalog.jsonb_typeof(item.value #> '{_payload,provenance}') is distinct from 'object'
      or nullif(pg_catalog.btrim(item.value #>> '{_payload,provenance,baselineCode}'), '') is null
      or nullif(pg_catalog.btrim(item.value #>> '{_payload,provenance,versionLabel}'), '') is null
      or nullif(pg_catalog.btrim(item.value #>> '{_payload,provenance,artifactFilename}'), '') is null
      or coalesce(item.value #>> '{_payload,provenance,artifactSha256}', '') !~ '^[0-9a-fA-F]{64}$'
      or nullif(pg_catalog.btrim(item.value #>> '{_payload,provenance,sourceSheet}'), '') is null
      or case
           when pg_catalog.jsonb_typeof(item.value #> '{_payload,provenance,sourceRow}') = 'number'
             and (item.value #>> '{_payload,provenance,sourceRow}') ~ '^[0-9]+$'
           then (item.value #>> '{_payload,provenance,sourceRow}')::numeric <= 0
           else true
         end
      or nullif(pg_catalog.btrim(item.value #>> '{_payload,provenance,sourceCellRange}'), '') is null
    )
    into v_node_count, v_distinct_id_count, v_invalid_count
  from pg_catalog.jsonb_array_elements(v_nodes) item(value);

  select count(*)
    into v_duplicate_path_count
  from (
    select item.value ->> '_comparisonPath'
    from pg_catalog.jsonb_array_elements(v_nodes) item(value)
    where item.value ->> '_mappingKind' = 'ELEMENT_MAPPING'
    group by item.value ->> '_comparisonPath'
    having count(*) > 1
  ) duplicates;

  if v_node_count <> v_distinct_id_count
     or v_invalid_count <> 0
     or v_duplicate_path_count <> 0 then
    raise exception 'candidate governed mapping set failed UI contract validation'
      using errcode = '23514';
  end if;

  v_section_element := s2t_fhir_api._build_lovable_children_from_nodes(
    v_nodes, 'medication-request-cato--element-mapping', null
  );
  v_section_status := s2t_fhir_api._build_lovable_children_from_nodes(
    v_nodes, 'medication-request-cato--status-mapping-rule', null
  );
  v_section_guidance := s2t_fhir_api._build_lovable_children_from_nodes(
    v_nodes, 'medication-request-cato--governance-guidance', null
  );

  with recursive represented(node) as (
    select value
    from pg_catalog.jsonb_array_elements(
      v_section_element || v_section_status || v_section_guidance
    )
    union all
    select child.value
    from represented parent
    cross join lateral pg_catalog.jsonb_array_elements(
      coalesce(parent.node -> 'children', '[]'::jsonb)
    ) child(value)
  )
  select count(*) into v_represented_count from represented;

  if v_represented_count <> v_node_count then
    raise exception 'candidate governed mapping hierarchy is incomplete'
      using errcode = '23514';
  end if;

  return pg_catalog.jsonb_build_object(
    'id', 'medication-request-cato',
    'label', 'CATO MedicationRequest',
    'description', 'Governed CANDIDATE CATO to FHIR MedicationRequest mapping',
    'icon', 'pill',
    'baselineVersionId', p_baseline_version_id,
    'candidateLifecycleEventId', p_expected_candidate_lifecycle_event_id,
    'sections', pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object(
        'id', 'medication-request-cato--element-mapping',
        'label', 'Element mappings',
        'icon', 'list-tree',
        'description', 'Governed element mappings',
        'elements', v_section_element
      ),
      pg_catalog.jsonb_build_object(
        'id', 'medication-request-cato--status-mapping-rule',
        'label', 'Status mapping rules',
        'icon', 'workflow',
        'description', 'Governed status translation rules',
        'elements', v_section_status
      ),
      pg_catalog.jsonb_build_object(
        'id', 'medication-request-cato--governance-guidance',
        'label', 'Governance guidance',
        'icon', 'book-open',
        'description', 'Governed mapping guidance and decisions',
        'elements', v_section_guidance
      )
    ),
    'crossReferences', '[]'::jsonb
  );
end
$function$;

commit;
