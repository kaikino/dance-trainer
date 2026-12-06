#!/usr/bin/env python3
"""Tune and test the XGBoost step classifier with a dancer-grouped, nested split.

Usage: tune_xgb.py runs/all/windows.npz [--configs 30] [--out runs/xgb-tuned] [--procs N]

The question that matters is how well the board does for someone it has never
seen, so every split is by dancer (a run, let alone a step, from one dancer is
never on both sides):

  test        outer loop: each dancer in turn is held out entirely
  validation  inner loop: among the remaining dancers, each in turn is held out
              to score the candidate settings; the best mean wins
  train       the rest

Each outer fold therefore picks its own settings without ever looking at its
test dancer, and its test score is an honest estimate for a new dancer. The
final model is chosen the same way on all dancers (each held out in turn as the
validation set), trained on everyone, and written to --out with its settings
and scores; the deployed model (runs/tablet/xgb) is not touched.

Searched: max_depth, rounds, eta, min_child_weight, subsample,
colsample_bytree, lambda (random sample, fixed seed), and the landing rule the
features are computed with (dt/baseline.py features(landing=): "latest" = rules.c
today, "earliest" = the first impact peak). Settings whose model would need more
than --max-nodes tree nodes (8 bytes each in flash, export_xgb.py) are skipped.

Score: accuracy of the board's call (top class, then the routine limit,
export_xgb.board_call) on labelled steps, averaged per dancer so a dancer with
more steps does not dominate.

Quarter turns (turn_out / turn_in) are not the trees' to call: the board decides
them by rule from the foot's rotation (rules.c rules_turn, dt/baseline.py) before
the trees are asked. Steps labelled a turn or that the rule calls one are left
out of training and scoring here; the rule's own score on them is printed.
"""
import argparse
import json
import os
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
import xgboost as xgb

import export_xgb as E
import train_xgb as TX
from dt import baseline as B
from dt.protocol import StepClass
from features import FEATURES

DEFAULT = {"landing": "latest", "max_depth": 3, "rounds": 50, "eta": 0.3, "min_child_weight": 1,
           "subsample": 1.0, "colsample_bytree": 1.0, "lambda": 1.0}
_D: dict = {}      # per worker: the loaded data


def sample_configs(n: int, seed: int = 475) -> list[dict]:
    rng = np.random.default_rng(seed)
    out = [dict(DEFAULT), dict(DEFAULT, landing="earliest")]
    while len(out) < n:
        c = {"landing": str(rng.choice(["latest", "earliest"])),
             "max_depth": int(rng.choice([2, 3, 4, 5, 6])),
             "rounds": int(rng.choice([30, 50, 100, 200, 300])),
             "eta": float(rng.choice([0.03, 0.05, 0.1, 0.2, 0.3])),
             "min_child_weight": float(rng.choice([1, 2, 5, 10])),
             "subsample": float(rng.choice([0.6, 0.8, 1.0])),
             "colsample_bytree": float(rng.choice([0.6, 0.8, 1.0])),
             "lambda": float(rng.choice([0.5, 1.0, 3.0, 10.0]))}
        if c not in out:
            out.append(c)
    return out


def load(npz: str) -> dict:
    d = np.load(npz)
    x = {}
    for landing in ("latest", "earliest"):
        cache = Path(npz).with_name(f"features_{landing}.npy")
        if cache.exists() and cache.stat().st_mtime > Path(npz).stat().st_mtime:
            x[landing] = np.load(cache)
        else:
            f = [B.features(w, landing=landing) for w in d["x"]]
            x[landing] = np.array([[fi[k] for k in FEATURES.values()] for fi in f], dtype=np.float32)
            np.save(cache, x[landing])
    cache = Path(npz).with_name("turns.npy")
    if cache.exists() and cache.stat().st_mtime > Path(npz).stat().st_mtime:
        turn = np.load(cache)
    else:
        turn = np.array([int(B.turn(B.features(w))) for w in d["x"]])
        np.save(cache, turn)
    y = d["y"]
    labelled_turn = (y == StepClass.TURN_OUT) | (y == StepClass.TURN_IN)
    keep = ~labelled_turn & (turn == StepClass.NONE)    # the trees only ever see these
    right = (d["foot"] == "R").astype(np.float32)[:, None]
    sess = d["session"]
    masks = {s: TX.routine_mask(str(s)) for s in set(sess)}
    return {"X": {k: np.hstack([v, right])[keep] for k, v in x.items()}, "y": y[keep], "dancer": d["dancer"][keep],
            "session": sess[keep], "mask": np.array([masks[s] for s in sess])[keep],
            "turns": {"labelled": int(labelled_turn.sum()), "right": int(np.sum(labelled_turn & (turn == y))),
                      "false": int(np.sum(~labelled_turn & (turn != StepClass.NONE)))}}


def _init(npz: str) -> None:
    _D.update(load(npz))


def fit(c: dict, tr: np.ndarray) -> xgb.Booster:
    X, y = _D["X"][c["landing"]], _D["y"]
    params = {"objective": "multi:softprob", "num_class": TX.N_CLASSES, "max_depth": c["max_depth"], "eta": c["eta"],
              "min_child_weight": c["min_child_weight"], "subsample": c["subsample"],
              "colsample_bytree": c["colsample_bytree"], "lambda": c["lambda"], "verbosity": 0, "seed": 0, "nthread": 1}
    return xgb.train(params, xgb.DMatrix(X[tr], label=y[tr], feature_names=TX.INPUTS), num_boost_round=c["rounds"])


def calls(b: xgb.Booster, c: dict, te: np.ndarray) -> np.ndarray:
    p = b.predict(xgb.DMatrix(_D["X"][c["landing"]][te], feature_names=TX.INPUTS))
    return np.array([E.board_call(q, int(m))[0] for q, m in zip(p, _D["mask"][te])])


def n_nodes(b: xgb.Booster) -> int:
    return sum(len(t["left_children"]) for t in E.trees_of(b)[0])


def score_dancers(c: dict, dancers: list[str], max_nodes: int) -> dict:
    """Hold out each of `dancers` in turn (training on the others in the list)."""
    accs, nodes = {}, 0
    for v in dancers:
        tr = np.isin(_D["dancer"], [d for d in dancers if d != v])
        te = _D["dancer"] == v
        b = fit(c, tr)
        nodes = max(nodes, n_nodes(b))
        if nodes > max_nodes:
            return {"config": c, "score": -1.0, "per_dancer": {}, "nodes": nodes}
        accs[v] = float(np.mean(calls(b, c, te) == _D["y"][te]))
    return {"config": c, "score": float(np.mean(list(accs.values()))), "per_dancer": accs, "nodes": nodes}


def _job(args):
    return score_dancers(*args)


def search(ex, configs, dancers, max_nodes) -> list[dict]:
    res = list(ex.map(_job, [(c, dancers, max_nodes) for c in configs]))
    return sorted(res, key=lambda r: -r["score"])


def test_fold(args):
    c, train_dancers, test_dancer = args
    tr = np.isin(_D["dancer"], train_dancers)
    te = _D["dancer"] == test_dancer
    p = calls(fit(c, tr), c, te)
    return float(np.mean(p == _D["y"][te]))


def short(c: dict) -> str:
    return (f"{c['landing']:8s} depth {c['max_depth']} x {c['rounds']:3d} eta {c['eta']:<4g} mcw {c['min_child_weight']:<3g} "
            f"sub {c['subsample']:<3g} col {c['colsample_bytree']:<3g} lambda {c['lambda']:<4g}")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("windows", help="windows.npz from windows.py over every run (with dancer names)")
    ap.add_argument("--configs", type=int, default=30, help="settings tried (the default and its earliest-landing twin first)")
    ap.add_argument("--max-nodes", type=int, default=6000, help="tree nodes allowed (8 bytes each in flash)")
    ap.add_argument("--out", default="runs/xgb-tuned")
    ap.add_argument("--procs", type=int, default=os.cpu_count())
    a = ap.parse_args()
    _init(a.windows)
    dancers = sorted(set(_D["dancer"]))
    if len(dancers) < 3:
        raise SystemExit(f"need 3+ dancers for a dancer-grouped test and validation split, have {dancers}")
    configs = sample_configs(a.configs)
    print(f"{len(_D['y'])} labelled steps: " + ", ".join(f"{d} {np.sum(_D['dancer'] == d)}" for d in dancers)
          + f"; {len(configs)} settings")
    t = _D["turns"]
    print(f"Quarter turns, by the rule (not the trees): {t['right']}/{t['labelled']} labelled turns called right, "
          f"{t['false']} other steps called a turn\n")

    with ProcessPoolExecutor(a.procs, initializer=_init, initargs=(a.windows,)) as ex:
        print("Nested: test on each dancer; settings chosen by holding out each of the other dancers")
        outer = []
        for t in dancers:
            rest = [d for d in dancers if d != t]
            ranked = search(ex, configs, rest, a.max_nodes)
            best = ranked[0]
            test = list(ex.map(test_fold, [(best["config"], rest, t), (DEFAULT, rest, t)]))
            outer.append({"test_dancer": t, "best": best, "test": test[0], "test_default": test[1]})
            print(f"  test {t:6s} | best on validation ({', '.join(rest)}): {best['score']:.1%}  {short(best['config'])}")
            print(f"  {'':11s}| TEST {t}: tuned {test[0]:.1%}   default {test[1]:.1%}")
        mt, md = np.mean([o["test"] for o in outer]), np.mean([o["test_default"] for o in outer])
        print(f"\n  New-dancer estimate (mean over the three test dancers): tuned {mt:.1%}, default {md:.1%}")

        print("\nFinal settings: each of all dancers held out in turn as validation")
        ranked = search(ex, configs, dancers, a.max_nodes)
        for r in ranked[:5]:
            per = "  ".join(f"{d} {v:.1%}" for d, v in r["per_dancer"].items())
            print(f"  {r['score']:.1%}  ({per})  {r['nodes']:5d} nodes  {short(r['config'])}")
        dflt = next(r for r in ranked if r["config"] == DEFAULT)
        print(f"  default: {dflt['score']:.1%}  (rank {ranked.index(dflt) + 1} of {len(ranked)})")
        skipped = sum(r["score"] < 0 for r in ranked)
        if skipped:
            print(f"  {skipped} settings skipped: over {a.max_nodes} nodes")

    best = ranked[0]["config"]
    b = fit(best, np.ones(len(_D["y"]), bool))
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    b.save_model(out / "model.json")
    (out / "meta.json").write_text(json.dumps({
        "inputs": TX.INPUTS, "num_class": TX.N_CLASSES, "classes": {str(k): v for k, v in TX.NAMES.items()},
        "landing": best["landing"], "params": best, "steps": int(len(_D["y"])),
        "dancers": {d: int(np.sum(_D["dancer"] == d)) for d in dancers}, "groups": "dancer",
        "cv_accuracy_routine": ranked[0]["score"], "cv_per_dancer": ranked[0]["per_dancer"],
        "nested_test": [{"dancer": o["test_dancer"], "tuned": o["test"], "default": o["test_default"],
                         "settings": o["best"]["config"]} for o in outer],
        "nested_test_mean": mt, "nodes": n_nodes(b), "turn_rule": _D["turns"],
    }, indent=2))
    print(f"\nFinal model: {short(best)}, {n_nodes(b)} nodes (~{n_nodes(b) * 8 / 1024:.0f} KB) → {out}/model.json, meta.json")
    if best["landing"] != "earliest":
        print("  Note: it uses the latest-impact landing; the board's rules.c computes the earliest. Deploying it needs "
              "that rule back in rules.c (and dt/baseline.py's default) first.")


if __name__ == "__main__":
    main()
