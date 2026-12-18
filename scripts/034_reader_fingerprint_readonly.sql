-- Run before and after 034 as a TEST operator. Compare the metadata and ACTIVE
-- payload fingerprints between executions. The reader body hashes must change.
with readers(signature) as (
  values ('s2t_fhir_api.get_active_medication_request_cato()'),
         ('s2t_fhir_api.get_candidate_medication_request_cato(uuid,uuid)')
), active(doc) as materialized (
  select s2t_fhir_api.get_active_medication_request_cato()
)
select readers.signature,
       p.oid is not null as reader_exists,
       pg_catalog.pg_get_userbyid(p.proowner) as owner_name,
       p.provolatile,p.prosecdef,p.proconfig,p.proacl,
       pg_catalog.md5(pg_catalog.replace(p.prosrc, E'\r\n', E'\n')) as reader_body_fingerprint,
       active.doc is not null as active_read_succeeded,
       pg_catalog.md5(active.doc::text) as active_payload_fingerprint
from readers
left join pg_catalog.pg_proc p on p.oid=pg_catalog.to_regprocedure(readers.signature)
cross join active
order by readers.signature;
