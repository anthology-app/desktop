from measure_gpu import summarize


row = summarize({'presentation_intervals_us': list(range(20, 0, -1))}, None, [], {
    ('one', '1', 'decode'): 1000000000,
    ('one', '2', 'decode'): 2000000000,
    ('two', '1', 'decode'): 1000000000,
})
assert row['peak_kib'] is None and row['middle_rss_kib'] is None
assert row['presentation_p95_us'] == 19
assert row['drm_engine_seconds'] == {'one': {'decode': 3}, 'two': {'decode': 1}}
