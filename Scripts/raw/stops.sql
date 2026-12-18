-- Optional regeneration with DuckDB 2.0.1 from Scripts/raw. Synthetic only.
-- A nullable expression preserves the optional fields of the v1 schema.
CREATE TABLE sample AS
SELECT 'way' AS osm_type, i::BIGINT AS osm_id,
       CASE i
         WHEN 1 THEN map(['man_made','amenity','name','alt_name'], ['pier','restaurant','Μώλος','Molos'])
         WHEN 2 THEN map(['amenity','access'], ['restaurant','private'])
         WHEN 3 THEN map(['natural'], ['beach'])
         WHEN 4 THEN map(['amenity'], ['fuel'])
         WHEN 5 THEN map(['seamark:type','leisure'], ['buoy_lateral','marina'])
         WHEN 6 THEN map(['natural','name'], ['bay','Cala'])
         WHEN 7 THEN map(['leisure'], ['slipway'])
       END AS tags,
       {'xmin':8.99::DOUBLE-i*0.0001,'ymin':44.3::DOUBLE-i*0.0001,'xmax':9.01::DOUBLE+i*0.0001,'ymax':44.3::DOUBLE+i*0.0001} AS bbox,
       CASE WHEN i=7 THEN from_hex('01') ELSE from_hex('0102000000020000007B14AE47E1FA2140666666666626464085EB51B81E0522406666666666264640') END AS geometry
FROM range(1,8)t(i);

COPY (
  SELECT CASE WHEN random()>=0 THEN osm_type END AS osm_type,
         CASE WHEN random()>=0 THEN osm_id END AS osm_id,
         CASE WHEN random()>=0 THEN tags END AS tags,
         CASE WHEN random()>=0 THEN bbox END AS bbox,
         CASE WHEN random()>=0 THEN geometry END AS geometry
  FROM sample
) TO 'stops.parquet' (
  FORMAT PARQUET, PARQUET_VERSION V2, COMPRESSION ZSTD,
  KV_METADATA {geo:'{"version": "1.0.0", "primary_column": "geometry", "columns": {"geometry": {"encoding": "WKB", "geometry_types": ["LineString"]}}}'}
);
