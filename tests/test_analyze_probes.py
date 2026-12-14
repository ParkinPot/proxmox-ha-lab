import os
import sys

import pytest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "scripts"))
from analyze_probes import analyze, summarize  # noqa: E402


def probes(codes, step=100):
    return [(i * step, c) for i, c in enumerate(codes)]


def test_no_failure_means_zero_downtime():
    r = analyze(probes(["200"] * 5))
    assert (r["downtime_ms"], r["failed"], r["windows"], r["total"]) == (0, 0, 0, 5)


def test_downtime_runs_from_last_success_to_first_recovery():
    r = analyze(probes(["200", "200", "000", "000", "000", "200"]))
    assert r["downtime_ms"] == 400  # t=100 to t=500
    assert r["failed"] == 3
    assert r["windows"] == 1


def test_non_200_counts_as_failure():
    assert analyze(probes(["200", "503", "200"]))["downtime_ms"] == 200


def test_second_outage_is_counted_but_not_added():
    r = analyze(probes(["200", "000", "200", "000", "000", "200"]))
    assert r["downtime_ms"] == 200
    assert r["windows"] == 2


def test_unordered_input_is_sorted_by_start_time():
    data = probes(["200", "000", "200"])
    assert analyze(list(reversed(data)))["downtime_ms"] == 200


def test_longest_outage_and_pre_injection_noise_are_reported():
    # one noisy probe at t=100, fault injected at t=300, real outage t=300..700
    r = analyze(probes(["200", "000", "200", "000", "000", "000", "000", "200"]), inject_ms=300)
    assert r["downtime_ms"] == 200
    assert r["longest_ms"] == 500
    assert r["pre_failed"] == 1


@pytest.mark.parametrize("codes", [[], ["000", "200"], ["200", "000", "000"], ["200", "000", "200", "000"]])
def test_unusable_runs_are_rejected(codes):
    with pytest.raises(ValueError):
        analyze(probes(codes))


def test_summary_reports_median_and_max_per_mode():
    rows = [
        {"mode": "a", "downtime_ms": str(v), "longest_ms": str(v + 10), "failed_probes": "1", "pre_failed": "0"}
        for v in (300, 100, 200)
    ] + [{"mode": "b", "downtime_ms": "50", "longest_ms": "50", "failed_probes": "0", "pre_failed": "2"}]
    s = summarize(rows)
    assert s["a"] == {
        "trials": 3,
        "median_ms": 200,
        "min_ms": 100,
        "max_ms": 300,
        "longest_median_ms": 210,
        "longest_max_ms": 310,
        "pre_failed_total": 0,
        "failed_probes_max": 1,
    }
    assert s["b"]["pre_failed_total"] == 2
