#!/usr/bin/env python3
"""CI-only synthetic feature fixture for actual indexed Lyrion Track objects."""
import hashlib
import json
from pathlib import Path
import sqlite3
import struct
import sys
import time
from contextlib import closing

from ci_lyrion_catalog_identity import BASENAMES as NAMES, LARGE_COHORT

# Background rows model table size, not actual indexed or analysed audio.
FEATURE_CATALOG_TRACKS = 65136 if LARGE_COHORT else len(NAMES)
BACKGROUND = FEATURE_CATALOG_TRACKS - len(NAMES)


def background_keys():
    return (f"synthetic-background/track-{i:05d}.flac" for i in range(BACKGROUND))


def prepare(evidence, music, probe):
    rows = json.loads(evidence.read_text(encoding="utf-8"))["tracks"]
    if len(rows) != len(NAMES) or len({r["lms_track_id"] for r in rows}) != len(NAMES):
        raise ValueError("unexpected distinct catalog ID count")
    for row, name in zip(rows, NAMES):
        if (row["root_relative_key"] != "essentia-staging/"+name
                or row["host_path"] != "/music/essentia-staging/"+name):
            raise ValueError("unexpected synthetic source")
    with closing(sqlite3.connect(probe/"bliss.sqlite")) as b:
        b.execute("CREATE TABLE TracksV2(File TEXT PRIMARY KEY, Ignore INTEGER)")
        b.executemany("INSERT INTO TracksV2 VALUES(?,0)",
                      [(r["root_relative_key"],) for r in rows])
        b.executemany("INSERT INTO TracksV2 VALUES(?,0)", ((key,) for key in background_keys()))
        b.commit()
    with closing(sqlite3.connect(probe/"features.sqlite")) as s:
        s.executescript("""PRAGMA user_version=3;
            CREATE TABLE feature_models(model_key TEXT PRIMARY KEY,preprocessing_version TEXT,
                aggregation TEXT,classes_json TEXT,validated_against_essentia INTEGER);
            CREATE TABLE feature_tracks(track_file TEXT,model_id TEXT,capability TEXT,
                audio_sha256 TEXT,model_key TEXT,scores_f32_le BLOB,PRIMARY KEY(track_file,model_id));
            CREATE TABLE feature_track_state(track_file TEXT,model_id TEXT,file_size INTEGER,
                model_key TEXT,PRIMARY KEY(track_file,model_id));""")
        for model,cap,n in (("genre","genre",87),("moodtheme","mood_theme",56)):
            s.execute("INSERT INTO feature_models VALUES(?,?,?,?,0)",
                      (model+"-fixture","pre","mean",json.dumps(["label"+str(i) for i in range(n)])))
            for i,r in enumerate(rows):
                key=r["root_relative_key"]
                data=(music/key).read_bytes()
                v=[j/100 for j in range(n)]
                if model=="moodtheme" and i in (1, 201, 401):
                    v=[1-x for x in v]
                s.execute("INSERT INTO feature_tracks VALUES(?,?,?,?,?,?)",
                          (key,model,cap,hashlib.sha256(data).hexdigest(),
                           model+"-fixture",struct.pack("<"+"f"*n,*v)))
                # Candidate B's Mood vector exists but its recorded source size is stale.
                s.execute("INSERT INTO feature_track_state VALUES(?,?,?,?)",
                          (key,model,len(data)+(1 if model=="moodtheme" and i==2 else 0),
                           model+"-fixture"))
            # Populate the rest of the feature database with indexed,
            # synthetic complete heads; no files or Lyrion objects are
            # created for background rows, and they are never admitted.
            background_blob = struct.pack("<"+"f"*n, *(j/100 for j in range(n)))
            background_hash = hashlib.sha256(b"synthetic background fixture").hexdigest()
            s.executemany("INSERT INTO feature_tracks VALUES(?,?,?,?,?,?)",
                          ((key,model,cap,background_hash,model+"-fixture",background_blob)
                           for key in background_keys()))
            s.executemany("INSERT INTO feature_track_state VALUES(?,?,?,?)",
                          ((key,model,16044,model+"-fixture") for key in background_keys()))
        s.commit()
        for table in ("feature_tracks", "feature_track_state"):
            if s.execute(f"SELECT count(*) FROM {table}").fetchone()[0] != 2*FEATURE_CATALOG_TRACKS:
                raise ValueError("synthetic feature population mismatch")
    for f in (probe/"bliss.sqlite",probe/"features.sqlite"):
        f.chmod(0o444)
    # Atomic handoff to the test-only timer in the disposable LMS server.
    pending=probe/"request.tmp"
    pending.write_text(json.dumps({"tracks":rows,"feature_catalog_tracks":FEATURE_CATALOG_TRACKS}),encoding="utf-8")
    pending.chmod(0o444)
    pending.rename(probe/"request.json")


def prepare_mixer(probe):
    # Synthetic Bliss startup DB for the actual unmodified native server.
    columns = ["Tempo","Zcr","MeanSpectralCentroid","StdDevSpectralCentroid",
               "MeanSpectralRolloff","StdDevSpectralRolloff","MeanSpectralFlatness",
               "StdDevSpectralFlatness","MeanLoudness","StdDevLoudness"] + [
                   "Chroma"+str(i) for i in range(1,14)]
    with closing(sqlite3.connect(probe/"mixer.sqlite")) as db:
        db.execute("CREATE TABLE TracksV2(File TEXT PRIMARY KEY, Ignore INTEGER, Genre TEXT,"
                   + ",".join(c+" REAL" for c in columns)+")")
        db.executemany("INSERT INTO TracksV2 VALUES("+",".join("?" for _ in range(26))+")",
                       [("essentia-staging/"+name,0,"Fixture",*[(i+j+1)/100 for j in range(23)])
                        for i,name in enumerate(NAMES)])
        db.commit()
    (probe/"mixer.sqlite").chmod(0o666)


def verify(probe, destination, lab=False):
    deadline=time.monotonic()+90
    while time.monotonic()<deadline:
        path=probe/"result.json"
        if path.exists():
            result=json.loads(path.read_text(encoding="utf-8"))
            if result.get("status")!="PASS":
                raise RuntimeError("in-process probe failed: "+str(result.get("stage"))+" "+str(result.get("error", "")))
            expected={"actual_lms_track_objects":3,"mapped_tracks":3,
                      "genre_signals":2,"mood_signals":1,
                      "stale_mood_withheld":True,"singleton_equal":True,
                      "source_databases_unchanged":True,"factory_unavailable":True,
                      "native_reaped":True,"job_artifacts_removed":True,
                      "generation_retained":True,"feature_analysis_performed":False}
            if lab:
                expected={"actual_lms_track_objects":len(NAMES),"real_lab_http_requests":3,"native_reaped":3,
                          "feature_catalog_tracks":FEATURE_CATALOG_TRACKS,
                          "candidates_per_job":len(NAMES)-1,"expected_native_signals":2*(len(NAMES)-1)-1,
                          "observer_profiles":0,"active_profiles":1,"identical_native_signals":True,
                          "controlled_selection_equal":True,"frozen_identity_and_digest_preserved":True,
                          "source_databases_unchanged":True,"all_job_artifacts_released":True,
                          "generation_retained":True,"full_dstm_test":False}
            for k,v in expected.items():
                if result.get(k)!=v:
                    raise RuntimeError("missing in-process proof: "+k)
            if lab:
                if LARGE_COHORT and result.get("generation_bytes",0) <= 4*1024*1024:
                    raise RuntimeError("large generation not exercised")
                for field in ("generation_bytes", "generation_publication_ms"):
                    if not isinstance(result.get(field),(int,float)) or result[field]<0:
                        raise RuntimeError("missing generation measurement: "+field)
                for case in result["cases"]:
                    for field in ("elapsed_ms","factory_ms","transport_and_native_ms"):
                        if not isinstance(case.get(field),(int,float)) or case[field]<0:
                            raise RuntimeError("missing bounded phase measurement: "+field)
            destination.write_text(json.dumps(result,indent=2)+"\n",encoding="utf-8")
            print("PASS: real Lab HTTP guidance gate" if lab else "PASS: actual Slim::Schema::Track -> generation bundle -> native v3 scores")
            print(json.dumps(result,indent=2))
            return
        time.sleep(1)
    raise RuntimeError("in-process test-only timer did not produce bounded evidence")


if __name__=="__main__":
    if len(sys.argv)==5 and sys.argv[1]=="prepare":
        prepare(*(Path(x) for x in sys.argv[2:]))
    elif len(sys.argv)==4 and sys.argv[1] in ("verify", "verify-lab"):
        verify(*(Path(x) for x in sys.argv[2:]), lab=sys.argv[1]=="verify-lab")
    elif len(sys.argv)==3 and sys.argv[1]=="prepare-mixer":
        prepare_mixer(Path(sys.argv[2]))
    else:
        sys.exit("CI only: prepare EVIDENCE MUSIC PROBE | verify PROBE OUTPUT")
