-- Optional regeneration with DuckDB 2.0.1 from Scripts/raw. Synthetic only.
-- A nullable expression preserves the optional fields of the v1 schema.
CREATE TABLE sample AS
SELECT 'way' AS osm_type, i::BIGINT AS osm_id,
       map(['man_made','name'],['pier','Píer']) AS tags,
       {'xmin':8.99::DOUBLE,'ymin':44.3::DOUBLE,'xmax':9.01::DOUBLE,'ymax':44.3::DOUBLE} AS bbox,
       from_hex('0102000000020000007B14AE47E1FA2140666666666626464085EB51B81E0522406666666666264640') AS geometry
FROM range(1,5)t(i);

COPY (
  SELECT CASE WHEN random()>=0 THEN osm_type END AS osm_type,
         CASE WHEN random()>=0 THEN osm_id END AS osm_id,
         CASE WHEN random()>=0 THEN tags END AS tags,
         CASE WHEN random()>=0 THEN bbox END AS bbox,
         CASE WHEN random()>=0 THEN geometry END AS geometry
  FROM sample
) TO 'seam.parquet' (
  FORMAT PARQUET, PARQUET_VERSION V2, COMPRESSION ZSTD,
  KV_METADATA {geo:'{"version": "1.0.0", "primary_column": "geometry", "columns": {"geometry": {"encoding": "WKB", "geometry_types": ["LineString"]}}}'}
);
