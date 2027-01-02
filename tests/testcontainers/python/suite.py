# /// script
# requires-python = ">=3.12"
# dependencies = ["testcontainers[localstack,mongodb]==4.15.0", "psycopg[binary]", "boto3"]
# ///
"""Testcontainers-python against Noodle. Containers are left running on purpose: Ryuk must remove them."""
import os
import time

import docker
import psycopg
from testcontainers.localstack import LocalStackContainer
from testcontainers.mongodb import MongoDbContainer
from testcontainers.postgres import PostgresContainer


def timed(name, inner_port, container):
    began = time.monotonic()
    container.start()
    port = container.get_exposed_port(inner_port)
    print(f"TIMING python {name} {time.monotonic() - began:.1f}s port={port}", flush=True)
    return container


pg = timed("postgres", 5432, PostgresContainer("postgres:17-alpine", driver=None))
with psycopg.connect(pg.get_connection_url()) as conn:
    assert conn.execute("select 40 + 2").fetchone()[0] == 42

mongo = timed("mongodb", 27017, MongoDbContainer("mongo:8"))
items = mongo.get_connection_client().e2e.items
items.insert_one({"n": 7})
assert items.find_one({"n": 7})["n"] == 7

stack = timed("localstack", 4566, LocalStackContainer("localstack/localstack:4.14.0", region_name="us-east-1").with_services("s3"))
s3 = stack.get_client("s3")
s3.create_bucket(Bucket="e2e")
s3.put_object(Bucket="e2e", Key="k", Body=b"hi")
assert s3.get_object(Bucket="e2e", Key="k")["Body"].read() == b"hi"

ryuk = next((c for c in docker.from_env().containers.list() if "ryuk" in c.attrs["Config"]["Image"]), None)
assert ryuk, "Ryuk is not running"
# Ryuk removes only what it was told about, over a published port. Without this line it would quit and leave everything.
log = ryuk.logs().decode()
assert "Adding" in log, f"Ryuk never got the session label:\n{log}"

# testcontainers-python stops Ryuk itself at a clean exit (atexit), so Ryuk's own cleanup only runs when the process dies.
# Leave the way a crashed or killed test run does: the socket closes and Ryuk removes everything after its timeout.
os._exit(0)
