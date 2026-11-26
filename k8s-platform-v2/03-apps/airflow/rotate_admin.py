"""Weekly Airflow admin login rotation (CronJob airflow-admin-rotation, namespace airflow).

1. New random password for the FAB user in secret airflow-admin-creds (key "username").
2. Secret first: password=new, previous-password=old (so a failed run can always be undone).
3. Password set in the Airflow DB, then verified by a real login against the API server (/auth/token).
4. Any failure: DB and secret are put back to the old password, the job fails.
Passwords are never printed.  Rotate now:
    kubectl -n airflow create job --from=cronjob/airflow-admin-rotation airflow-admin-rotate-now
"""

import base64
import datetime
import json
import os
import secrets
import sys
import urllib.error
import urllib.request

from kubernetes import client, config

NS = os.environ.get("POD_NAMESPACE", "airflow")
SECRET = "airflow-admin-creds"
API = os.environ.get("AIRFLOW_API_URL", "http://airflow-api-server.airflow.svc.cluster.local:8080")


def log(msg):
    print(f"[{datetime.datetime.now(datetime.timezone.utc):%Y-%m-%dT%H:%M:%SZ}] {msg}", flush=True)


def b64(s):
    return base64.b64encode(s.encode()).decode()


def set_db_password(username, password):
    from airflow.providers.fab.auth_manager.cli_commands.utils import get_application_builder

    with get_application_builder() as appbuilder:
        user = appbuilder.sm.find_user(username=username)
        if user is None:
            raise RuntimeError(f"user {username!r} not found")
        appbuilder.sm.reset_password(user.id, password)


def login_ok(username, password):
    req = urllib.request.Request(
        f"{API}/auth/token",
        data=json.dumps({"username": username, "password": password}).encode(),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status in (200, 201) and "access_token" in json.loads(r.read())
    except urllib.error.HTTPError:
        return False


def main():
    config.load_incluster_config()
    v1 = client.CoreV1Api()
    sec = v1.read_namespaced_secret(SECRET, NS)
    username = base64.b64decode(sec.data["username"]).decode()
    old = base64.b64decode(sec.data["password"]).decode()

    if not login_ok(username, old):
        log("current password in the secret does not log in; not rotating")
        return 1

    new = secrets.token_urlsafe(24)
    now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    v1.patch_namespaced_secret(SECRET, NS, {
        "data": {"password": b64(new), "previous-password": b64(old)},
        "metadata": {"annotations": {"rotation/last-attempt": now}},
    })
    log(f"secret updated (new password for {username}); setting it in Airflow")

    try:
        set_db_password(username, new)
        if not login_ok(username, new):
            raise RuntimeError("login with the new password failed")
    except Exception as exc:
        # The DB may or may not hold the new password (reset_password can fail after it committed).
        # Never leave the secret pointing at a password that doesn't log in.
        log(f"rotation failed ({type(exc).__name__}: {exc}); rolling back")
        try:
            set_db_password(username, old)
        except Exception as exc2:
            log(f"setting the old password failed too ({type(exc2).__name__})")
        if login_ok(username, old):
            v1.patch_namespaced_secret(SECRET, NS, {"data": {"password": b64(old)}})
            log("rolled back: old password restored and verified")
        elif login_ok(username, new):
            log("old password could not be restored; the NEW password works and stays in the secret")
        else:
            log("NEITHER password logs in; secret keeps new password, old one in key previous-password")
        return 1

    v1.patch_namespaced_secret(SECRET, NS, {"metadata": {"annotations": {"rotation/last-rotated": now}}})
    log("rotation done and verified with a login")
    return 0


if __name__ == "__main__":
    sys.exit(main())
