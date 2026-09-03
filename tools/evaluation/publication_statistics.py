#!/usr/bin/env python3
"""Authoritative deterministic statistics for QShell publication metrics."""

from __future__ import annotations

from decimal import Context, Decimal, ROUND_HALF_EVEN, localcontext
from typing import Any

WILSON_METHOD = "wilson-score"
WILSON_CONFIDENCE = "0.95"
WILSON_Z_TEXT = "1.959963984540054"
WILSON_DECIMAL_PRECISION = 80

_WILSON_Z = Decimal(WILSON_Z_TEXT)
_DECIMAL_CONTEXT = Context(prec=WILSON_DECIMAL_PRECISION, rounding=ROUND_HALF_EVEN)


def _validate_binomial_counts(failures: int, trials: int) -> None:
    if (
        isinstance(failures, bool)
        or isinstance(trials, bool)
        or not isinstance(failures, int)
        or not isinstance(trials, int)
        or failures < 0
        or trials < 0
        or failures > trials
    ):
        raise ValueError("binomial counts are invalid")


def decimal_text(value: Decimal) -> str:
    """Return canonical fixed-point decimal text without insignificant zeros."""
    text = format(value, "f")
    if "." in text:
        text = text.rstrip("0").rstrip(".")
    return "0" if text in {"", "-0"} else text


def exact_rate(failures: int, trials: int) -> dict[str, Any]:
    """Retain a binomial rate's exact integer ratio and deterministic decimal."""
    _validate_binomial_counts(failures, trials)
    if trials == 0:
        return {"numerator": failures, "denominator": trials, "decimal": None}
    with localcontext(_DECIMAL_CONTEXT):
        decimal = Decimal(failures) / Decimal(trials)
    return {
        "numerator": failures,
        "denominator": trials,
        "decimal": decimal_text(decimal),
    }


def wilson_score_interval(failures: int, trials: int) -> dict[str, Any]:
    """Return the authoritative two-sided 95% Wilson score interval."""
    _validate_binomial_counts(failures, trials)
    result: dict[str, Any] = {
        "method": WILSON_METHOD,
        "confidence": WILSON_CONFIDENCE,
        "z": WILSON_Z_TEXT,
        "decimal_precision": WILSON_DECIMAL_PRECISION,
        "lower": None,
        "upper": None,
    }
    if trials == 0:
        return result

    with localcontext(_DECIMAL_CONTEXT):
        n = Decimal(trials)
        estimate = Decimal(failures) / n
        z_squared = _WILSON_Z * _WILSON_Z
        denominator = Decimal(1) + z_squared / n
        center = (estimate + z_squared / (Decimal(2) * n)) / denominator
        radicand = estimate * (Decimal(1) - estimate) / n + z_squared / (
            Decimal(4) * n * n
        )
        half_width = _WILSON_Z * radicand.sqrt() / denominator
        lower = max(Decimal(0), center - half_width)
        upper = min(Decimal(1), center + half_width)

    result["lower"] = decimal_text(lower)
    result["upper"] = decimal_text(upper)
    return result
