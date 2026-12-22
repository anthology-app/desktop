from measure_gpu import schedule, summarize


devices = {}
row = summarize({'presentation_intervals_us': list(range(20, 0, -1))}, None, [], {
    ('one', '1', 'decode'): 1000000000,
    ('one', '2', 'decode'): 2000000000,
    ('two', '1', 'decode'): 1000000000,
}, devices)
assert row['peak_kib'] is None and row['middle_rss_kib'] is None
assert row['presentation_p95_us'] == 19
assert row['drm_engine_seconds'] == {'gpu0': {'decode': 3}, 'gpu1': {'decode': 1}}
next_row = summarize({'presentation_intervals_us': []}, None, [], {
    ('two', '2', 'gfx'): 1000000000,
    (None, '3', 'gfx'): 2000000000,
}, devices)
assert next_row['drm_engine_seconds'] == {'gpu1': {'gfx': 1}, 'unknown': {'gfx': 2}}

timing = summarize({'presentation_intervals_us': [0, 17000, 37500],
                    'frame_clock_intervals_us': [16500, 17000, 17500]}, 95, [1, 2, 3, 4], {})
assert timing['presentation_nonpositive'] == 1
assert timing['presentation_over_33334_us'] == 1
assert timing['frame_clock_over_33334_us'] == 0 and timing['frame_clock_p95_us'] == 17500
assert timing['middle_rss_kib'] == 2.5
runs = list(schedule(3, 10))
assert len(runs) == len(set(runs)) == 99
assert {r for r, _, _ in runs[:9]} == {-1}
assert {build for _, _, build in runs[9:18:3]} == {0, 1, 2}
