#!/usr/bin/env python3
"""Provision authentik proxy provider for code-server (forward-auth).

Written against authentik 2026.11 API (verified via /api/v3/schema/):
  - Flows:        GET /flows/instances/  (slug query param; flow refs are slugs)
  - Proxy provider: /providers/proxy/    (mode=forward_single; internal_host
                                          is exclusive with forward mode)
  - Outposts:     /outposts/instances/   (types: proxy/ldap/radius/rac only;
                                          the embedded outpost is auto-created
                                          and must be attached to, not created)
  - Policies:     /policies/expression/ + /policies/bindings/
                  (target is the Application's pbm_uuid -- providers are
                  not PolicyBindingModel targets; order is required)

Idempotent: re-running updates the existing provider in place (matched by
name) and re-attaches it to the embedded outpost.

Prerequisites (one-time, manual):
  1. Service account `svc-code-server` in Authentik-Admins, with an API
     token stored in secrets.enc.yaml as `authentik_api_token`
     (via `make secrets-edit`).
  2. Group `code-server` containing the human users allowed to edit code.
     Required: provisioning aborts before any mutation if the group is
     absent, so an unrestricted provider is never created.

Usage (via make, which injects secrets):
  make authentik-code-server

Env:
  AUTHENTIK_API_TOKEN  required
  AUTHENTIK_BASE_URL   default http://127.0.0.1:19000
  CODE_SERVER_GROUP    default code-server
  CODE_SERVER_DOMAIN   default code.bardi.ch
  VERBOSE              binary 0/1 (default 0): 0 = final verdict only,
                       1 = progress/detail via vlog()
"""

import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

BASE = os.environ.get("AUTHENTIK_BASE_URL", "http://127.0.0.1:19000").rstrip("/")
TOKEN = os.environ.get("AUTHENTIK_API_TOKEN", "")
DOMAIN = os.environ.get("CODE_SERVER_DOMAIN", "code.bardi.ch")
GROUP = os.environ.get("CODE_SERVER_GROUP", "code-server")
PROVIDER_NAME = f"code-server ({DOMAIN})"
EMBEDDED_OUTPOST_NAME = "authentik Embedded Outpost"

# VERBOSE is binary: 0 = verdicts only, 1 = progress/detail (shell-side
# $(VLOG) equivalent). Non-numeric values fall back to 0.
try:
    VERBOSE = max(0, min(1, int(os.environ.get("VERBOSE", "0"))))
except ValueError:
    VERBOSE = 0


def vlog(*args, **kwargs):
    """Progress/detail output: suppressed unless VERBOSE=1."""
    if VERBOSE >= 1:
        print(*args, **kwargs)


def api(method, path, body=None):
    req = urllib.request.Request(
        f"{BASE}/api/v3{path}",
        method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={
            "Authorization": f"Bearer {TOKEN}",
            "Content-Type": "application/json",
            "Accept": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(req) as resp:
            return json.loads(resp.read() or b"null")
    except urllib.error.HTTPError as e:
        raise SystemExit(f"{method} {path} -> HTTP {e.code}: {e.read().decode(errors='replace')[:500]}")


def list_all(path, params=None):
    """Paginate a list endpoint; return all results."""
    results, page = [], 1
    while True:
        qs = dict(params or {}, page=page, page_size=100)
        data = api("GET", f"{path}?{urllib.parse.urlencode(qs)}")
        results.extend(data.get("results", []))
        if not data.get("next"):
            return results
        page += 1


def find_by_name(path, name, params=None):
    return next((i for i in list_all(path, params) if i.get("name") == name), None)


def flow_pk(slug):
    """Resolve a flow by slug; return its pk (provider refs use UUIDs)."""
    flows = list_all("/flows/instances/", {"slug": slug})
    if not flows:
        raise SystemExit(f"flow not found: {slug}")
    return flows[0]["pk"]


def resolve_group(name):
    """Return the group with exactly this name, or abort.

    Fail-closed: callers must resolve the group before any mutation so a
    missing group can never leave an unrestricted provider behind.
    """
    groups = list_all("/core/groups/", {"search": name})
    group = next((g for g in groups if g["name"] == name), None)
    if not group:
        raise SystemExit(
            f"group {name!r} not found — refusing to provision an "
            "unrestricted provider. Create the group and re-run."
        )
    return group


def ensure_policy(name, expression):
    """Create or update the expression policy; return it."""
    policy = find_by_name("/policies/expression/", name)
    if not policy:
        policy = api("POST", "/policies/expression/", {
            "name": name,
            "expression": expression,
        })
        vlog(f"created policy pk={policy['pk']}")
    elif policy.get("expression") != expression:
        policy = api("PATCH", f"/policies/expression/{policy['pk']}/",
                     {"expression": expression})
        vlog(f"updated policy pk={policy['pk']} expression")
    else:
        vlog(f"reusing policy pk={policy['pk']}")
    return policy


def ensure_binding(target, policy_pk):
    """Ensure an enabled binding of `policy_pk` to `target`.

    Verifies the binding references the expected policy (not merely that
    some binding exists) and repairs a disabled binding. Idempotent:
    an already-correct binding is left untouched.
    """
    for binding in list_all("/policies/bindings/"):
        if binding.get("target") == target and binding.get("policy") == policy_pk:
            if not binding.get("enabled"):
                api("PATCH", f"/policies/bindings/{binding['pk']}/",
                    {"enabled": True})
                vlog(f"re-enabled policy binding pk={binding['pk']}")
            else:
                vlog("access policy already bound")
            return binding
    api("POST", "/policies/bindings/", {
        "target": target,
        "policy": policy_pk,
        "order": 0,
        "enabled": True,
    })
    vlog("access policy bound")


def main():
    if not TOKEN:
        raise SystemExit("AUTHENTIK_API_TOKEN not set (add authentik_api_token to secrets.enc.yaml)")

    # 0. Fail closed: resolve the access group before any mutation, so a
    #    missing group aborts instead of provisioning an unrestricted
    #    provider (code-server runs with auth: none; forward-auth is the
    #    sole gate).
    group = resolve_group(GROUP)

    # 1. Proxy provider (forward-auth / Caddy mode). No internal_host:
    #    it is exclusive with forward_single.
    payload = {
        "name": PROVIDER_NAME,
        # authentication_flow must stay null: setting it to
        # default-authentication-flow makes the outpost re-run the
        # authentication flow on every forward_auth check, looping
        # back to auth.bardi.ch instead of accepting the session.
        # (Verified against the working open-webui provider, pk 12,
        # whose authentication_flow is null.)
        "authentication_flow": None,
        # authorization_flow must be a require_authenticated flow, not
        # default-authentication-flow: AuthorizationFlowInitView.get()
        # plans the authorization flow and calls to_redirect() without
        # `next`, so a source login from the identification stage loses
        # the authorize URL and _prepare_flow falls back to
        # authentik_core:if-user (dashboard) instead of returning to
        # /application/o/authorize/. With a require_authenticated flow,
        # unauthenticated users go through handle_no_permission(), which
        # passes next=<authorize URL> into the authentication flow, so
        # _prepare_flow captures it as PLAN_CONTEXT_REDIRECT.
        "authorization_flow": flow_pk(
            "default-provider-authorization-implicit-consent"
        ),
        "invalidation_flow": flow_pk("default-invalidation-flow"),
        "external_host": f"https://{DOMAIN}",
        "mode": "forward_single",
        "skip_path_regex": "",
        "basic_auth_enabled": False,
        "access_token_validity": "hours=12",
        "refresh_token_validity": "days=30",
    }
    existing = find_by_name("/providers/proxy/", PROVIDER_NAME)
    if existing:
        provider = api("PATCH", f"/providers/proxy/{existing['pk']}/", payload)
        vlog(f"updated provider pk={provider['pk']}")
    else:
        provider = api("POST", "/providers/proxy/", payload)
        vlog(f"created provider pk={provider['pk']}")

    # 2. Application linked to the provider. Policy bindings target
    #    applications (by pbm_uuid), not providers.
    app_slug = DOMAIN.replace(".", "-")
    app = next((a for a in list_all("/core/applications/")
                if a.get("slug") == app_slug), None)
    if app:
        if app.get("provider") != provider["pk"]:
            app = api("PATCH", f"/core/applications/{app['pk']}/",
                      {"provider": provider["pk"]})
            vlog(f"relinked application pk={app['pk']} to provider pk={provider['pk']}")
        else:
            vlog(f"reusing application pk={app['pk']}")
    else:
        app = api("POST", "/core/applications/", {
            "name": PROVIDER_NAME,
            "slug": app_slug,
            "provider": provider["pk"],
        })
        vlog(f"created application pk={app['pk']}")

    # 3. Access policy: only members of CODE_SERVER_GROUP. The group was
    #    resolved in step 0; if the policy or binding cannot be
    #    established, abort rather than leave an unrestricted application.
    policy_name = f"{PROVIDER_NAME} - group membership"
    # Group.is_member(user) is a method on Group, not User; use
    # User.all_groups() (recursive, includes ancestors) instead.
    expression = f'return request.user.all_groups().filter(pk="{group["pk"]}",).exists()'
    policy = ensure_policy(policy_name, expression)
    ensure_binding(app["pbm_uuid"], policy["pk"])

    # 4. Attach provider to the auto-created embedded outpost.
    outpost = find_by_name("/outposts/instances/", EMBEDDED_OUTPOST_NAME)
    if not outpost:
        raise SystemExit(f"embedded outpost {EMBEDDED_OUTPOST_NAME!r} not found — "
                         "is the authentik server running?")
    providers = list(outpost.get("providers", []))
    if provider["pk"] not in providers:
        providers.append(provider["pk"])
        api("PATCH", f"/outposts/instances/{outpost['pk']}/", {"providers": providers})
        vlog(f"attached provider to embedded outpost pk={outpost['pk']}")
    else:
        vlog("provider already attached to embedded outpost")

    print(f"OK: https://{DOMAIN} is gated by authentik (forward_auth -> {BASE}/outpost.goauthentik.io/auth/caddy)")


if __name__ == "__main__":
    main()
