"""Register Victronink's public reader client once for a Worker origin you control."""
import argparse
import json
import os
from pathlib import Path
import re
import stat
import sys
import tempfile
from urllib.error import HTTPError
from urllib.request import HTTPRedirectHandler, Request, build_opener


ENDPOINT = "https://mcp.victronenergy.com/register"
DEFAULT_FILE = Path.home() / ".config/victronink/public.registration.json"
DEPLOYMENT_FILE = Path(__file__).resolve().parents[1] / "reader/lib/deployment.lua"
MAX_REPLY = 262144


def metadata(origin):
    """Pin one exact redirect URI, including the path, for every reader."""
    origin = origin.removesuffix("/")
    host = origin.removeprefix("https://")
    labels = host.split(".")
    if (host == origin or len(origin) > 160 or len(labels) < 2
            or labels[-1].isdigit() or labels[-1] in {"local", "localhost"}
            or not all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", s) for s in labels)
            or (labels[-2:] == ["workers", "dev"] and len(labels) != 4)):
        raise ValueError("Use the deployed Worker's lowercase HTTPS origin, without a path or port.")
    return {
        "client_name": "Victronink",
        "redirect_uris": [origin + "/oauth/callback"],
        "token_endpoint_auth_method": "none",
        "grant_types": ["authorization_code", "refresh_token"],
        "response_types": ["code"],
        "scope": "vrm:read",
    }


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def submit(wanted):
    request = Request(ENDPOINT, data=json.dumps(wanted).encode(), method="POST", headers={
        "Content-Type": "application/json", "Accept": "application/json",
        "User-Agent": "Victronink/1.0 (+https://github.com/octoleo/victronink)",
    })
    try:
        reply = build_opener(NoRedirect()).open(request, timeout=20)
    except HTTPError as error:
        reply = error
    with reply:
        raw = reply.read(MAX_REPLY + 1)
        if len(raw) > MAX_REPLY:
            raise ValueError("Registration reply too large.")
        return {"status": reply.code, "response": json.loads(raw)}


def registration(path, wanted, apply):
    """Keep even an unverified reply private. An interrupted POST must not be retried blindly."""
    if Path(__file__).resolve().parents[1] in path.resolve().parents:
        raise PermissionError
    if apply:
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = path.parent.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
        raise PermissionError
    if apply:
        # Reserve the file before making the one and only HTTP request.
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as dest:
            record = submit(wanted)
            json.dump(record, dest)
            dest.flush()
            os.fsync(dest.fileno())
            return record
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as source:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                or info.st_mode & 0o077 or info.st_size > MAX_REPLY * 4):
            raise PermissionError
        return json.load(source)


def mismatches(reply, wanted):
    """Check the actual server response, without filling missing fields from the request."""
    failed = []
    client_id = reply.get("client_id")
    if not isinstance(client_id, str) or not re.fullmatch(r"[!-~]{1,256}", client_id):
        failed.append("client_id")
    if reply.get("client_secret") is not None:
        failed.append("client_secret")
    for key, expected in wanted.items():
        value = reply.get(key)
        if key == "grant_types" and isinstance(value, list) and all(isinstance(v, str) for v in value):
            value = sorted(value)
        if value != expected:
            failed.append(key)
    return failed


def configure_reader(origin, client_id):
    """Write just the two public values after verification, preserving any other deployment."""
    # For validated visible ASCII, JSON and Lua use identical quote and backslash escapes.
    source = f"return {{origin={json.dumps(origin)}, client_id={json.dumps(client_id)}}}\n"
    path = DEPLOYMENT_FILE
    if path.is_symlink() or not path.is_file():
        raise ValueError
    previous = path.read_text(encoding="utf-8")
    if previous == source:
        return
    if not re.fullmatch(r"(?:--[^\n]*\n)*return \{\}\s*", previous):
        raise ValueError
    # Keep the old module intact if writing the new one fails.
    with tempfile.TemporaryDirectory(dir=path.parent) as staging:
        staged = Path(staging) / path.name
        staged.write_text(source, encoding="ascii")
        staged.replace(path)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--origin", required=True, help="Final HTTPS Worker origin")
    parser.add_argument("--output", type=Path, default=DEFAULT_FILE,
                        help="Private record outside the project, default %(default)s")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--apply", action="store_true", help="Send one registration request")
    mode.add_argument("--show-id", action="store_true", help="Read only the verified public client ID offline")
    mode.add_argument("--configure-reader", action="store_true",
                      help="Write the verified origin and public client ID into the reader offline")
    args = parser.parse_args(argv)
    try:
        wanted = metadata(args.origin)
    except ValueError as exc:
        print(exc, file=sys.stderr)
        return 2
    if not args.show_id:
        print("OAuth callback", wanted["redirect_uris"][0])
    if not (args.apply or args.show_id or args.configure_reader):
        print("Dry run. Confirm you control this exact address before using --apply.")
        return 0
    try:
        record = registration(args.output, wanted, args.apply)
        status, reply = record["status"], record["response"]
        if type(status) is not int or not isinstance(reply, dict):
            raise ValueError
    except FileExistsError:
        print("Registration file exists. No request sent. Check it with --show-id.", file=sys.stderr)
        return 2
    except PermissionError:
        print("Use a private file and directory outside this project, owned by your account.", file=sys.stderr)
        return 2
    except (Exception, KeyboardInterrupt):
        print("Registration unverified. Check the private record and remote result before retrying.",
              file=sys.stderr)
        return 1
    if status not in (200, 201) or "error" in reply:
        reason = reply.get("error")
        if reason not in ("invalid_redirect_uri", "invalid_client_metadata", "invalid_token"):
            reason = "registration unverified"
        print("Victron returned HTTP", status, reason, file=sys.stderr)
        return 1
    failed = mismatches(reply, wanted)
    if failed:
        print("Unverified registration fields", ", ".join(failed), file=sys.stderr)
        return 1
    if args.configure_reader:
        try:
            configure_reader(args.origin.removesuffix("/"), reply["client_id"])
        except (OSError, ValueError):
            print("Cannot configure reader/lib/deployment.lua. Check the file and restore the empty "
                  "module before intentionally switching deployments.", file=sys.stderr)
            return 1
        print("Configured reader/lib/deployment.lua with the verified public client.")
    elif args.show_id:
        print(reply["client_id"])
    else:
        print("Public registration verified. Use --show-id to retrieve only the public client ID.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
