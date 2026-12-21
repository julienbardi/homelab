#!/usr/bin/env python3
"""Safely merge managed models into code-server configuration."""

import argparse
import json
import os
import re
import stat
import sys
import tempfile
from pathlib import Path


SECRET_REF = re.compile(r"^\$\{input:chat\.lm\.secret\.[^}]+\}$")


def fail(message):
    raise ValueError(message)


def read_json(path):
    with path.open(encoding="utf-8") as stream:
        return json.load(stream)


def validate_provider(provider, source=False, allow_empty_models=False):
    if not isinstance(provider, dict):
        fail("Provider must be an object")

    name = provider.get("name")
    if not isinstance(name, str) or not name.strip():
        fail("Provider has no valid name")

    if provider.get("vendor") != "customendpoint":
        fail(f"{name}: unsupported vendor")

    if provider.get("apiType") != "chat-completions":
        fail(f"{name}: unsupported API type")

    models = provider.get("models")

    if not isinstance(models, list) or (not models and not allow_empty_models):
        fail(f"{name}: models must be a nonempty array")

    ids = set()

    for model in models:
        if not isinstance(model, dict):
            fail(f"{name}: invalid model")

        model_id = model.get("id")
        url = model.get("url")

        if not isinstance(model_id, str) or not model_id:
            fail(f"{name}: invalid model ID")

        if model_id in ids:
            fail(f"{name}: duplicate model ID")

        ids.add(model_id)

        if not isinstance(url, str):
            fail(f"{name}: missing model URL")

        if not (
            url.startswith("https://")
            or url.startswith("http://")
        ):
            fail(f"{name}: invalid model URL")

        if url.startswith("http://") and not url.startswith(
            "http://10.89.12.50:1234/"
        ):
            fail(f"{name}: unexpected plaintext HTTP endpoint")

        if not url.endswith("/v1/chat/completions"):
            fail(f"{name}: unexpected API endpoint")

        for field in ("maxInputTokens", "maxOutputTokens"):
            value = model.get(field)

            if type(value) is not int or value <= 0:
                fail(f"{name}: invalid {field}")

        for field in ("toolCalling", "vision"):
            if type(model.get(field)) is not bool:
                fail(f"{name}: invalid {field}")

    if source and "apiKey" in provider:
        fail(f"{name}: repository must not contain API keys")

    if not source:
        key = provider.get("apiKey")

        if not isinstance(key, str) or not SECRET_REF.fullmatch(key):
            fail(f"{name}: missing valid secret reference")


def drop_ui_placeholders(document):
    """Drop blank placeholder models the UI writes when editing a provider.

    The Manage Language Models UI replaces a provider's models with a
    single empty entry (id/name/url "") while the API key is being
    edited. Such entries are not real models; the merge below replaces
    managed providers' models from the repository source anyway, so
    dropping them here lets the merge proceed instead of failing
    validation on the placeholder.
    """
    for provider in document:
        if not isinstance(provider, dict):
            continue
        models = provider.get("models")
        if isinstance(models, list):
            provider["models"] = [
                model for model in models
                if isinstance(model, dict) and model.get("id")
            ]
    return document


def validate_document(document, source=False, allow_empty_models=False):
    if not isinstance(document, list):
        fail("Configuration root must be an array")

    names = set()

    for provider in document:
        if not isinstance(provider, dict):
            fail("Provider must be an object")

        name = provider.get("name")

        if not isinstance(name, str) or not name.strip():
            fail("Provider has no valid name")

        if name in names:
            fail(f"Duplicate provider: {name}")

        names.add(name)

        if source or provider.get("vendor") == "customendpoint":
            validate_provider(
                provider, source=source, allow_empty_models=allow_empty_models
            )


def model_ids(provider):
    return {model["id"] for model in provider["models"]}


def merge(source, destination):
    result = [dict(provider) for provider in destination]
    claimed = set()

    for desired in source:
        matches = []

        for index, existing in enumerate(result):
            if existing.get("vendor") != "customendpoint":
                continue

            same_name = existing["name"] == desired["name"]
            same_model = bool(
                model_ids(existing) & model_ids(desired)
            )

            if same_name or same_model:
                matches.append(index)

        if len(matches) != 1:
            fail(
                f"{desired['name']}: expected exactly one existing "
                f"provider, found {len(matches)}"
            )

        index = matches[0]

        if index in claimed:
            fail("Multiple source providers match one destination")

        claimed.add(index)

        existing = result[index]

        key = existing.get("apiKey")

        if not isinstance(key, str) or not SECRET_REF.fullmatch(key):
            fail(f"{desired['name']}: no valid stored secret reference")

        updated = dict(existing)

        # Preserve the existing provider identity and secret reference.
        # Update only model definitions managed by the repository.
        updated["apiType"] = desired["apiType"]

        current_models = {
            model["id"]: model
            for model in existing["models"]
        }

        managed_ids = model_ids(desired)

        updated_models = []

        for model in existing["models"]:
            if model["id"] not in managed_ids:
                updated_models.append(model)

        for model in desired["models"]:
            previous = current_models.get(model["id"], {})
            combined = dict(previous)
            combined.update(model)
            updated_models.append(combined)

        updated["models"] = updated_models

        validate_provider(updated)
        result[index] = updated

    return result


def atomic_write(path, content):
    original = path.read_bytes()
    original_stat = path.stat()

    if original == content:
        print("UNCHANGED")
        return

    temporary = None

    try:
        fd, temporary = tempfile.mkstemp(
            prefix=".chatLanguageModels.",
            suffix=".tmp",
            dir=path.parent,
        )

        with os.fdopen(fd, "wb") as stream:
            os.fchmod(stream.fileno(), 0o600)
            stream.write(content)
            stream.flush()
            os.fsync(stream.fileno())

        # Fail rather than overwrite a concurrent editor change.
        current_stat = path.stat()

        if (
            path.read_bytes() != original
            or current_stat.st_ino != original_stat.st_ino
            or current_stat.st_mtime_ns != original_stat.st_mtime_ns
        ):
            fail("Destination changed during deployment")

        os.replace(temporary, path)
        temporary = None

        directory_fd = os.open(path.parent, os.O_RDONLY)

        try:
            os.fsync(directory_fd)
        finally:
            os.close(directory_fd)

        print("UPDATED")

    finally:
        if temporary is not None:
            os.unlink(temporary)


def main():
    parser = argparse.ArgumentParser()

    parser.add_argument("--source", required=True, type=Path)
    parser.add_argument("--destination", required=True, type=Path)

    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check", action="store_true")
    mode.add_argument("--apply", action="store_true")

    args = parser.parse_args()

    if args.source.is_symlink() or args.destination.is_symlink():
        fail("Symlinked configuration files are not supported")

    if not args.source.is_file():
        fail("Source configuration does not exist")

    if not args.destination.is_file():
        fail("Destination must already exist")

    destination_stat = args.destination.stat()

    if not stat.S_ISREG(destination_stat.st_mode):
        fail("Destination is not a regular file")

    if destination_stat.st_uid != os.getuid():
        fail("Destination is not owned by the current user")

    source = read_json(args.source)
    destination = read_json(args.destination)

    validate_document(source, source=True)
    # Tolerate UI placeholder models in the live file; merge() rebuilds
    # managed providers' models from the source.
    drop_ui_placeholders(destination)
    validate_document(destination, allow_empty_models=True)

    result = merge(source, destination)

    validate_document(result)

    content = (
        json.dumps(result, indent=2, ensure_ascii=False) + "\n"
    ).encode("utf-8")

    if args.check:
        if args.destination.read_bytes() == content:
            print("UNCHANGED")
        else:
            print("CHANGES REQUIRED")
        return

    atomic_write(args.destination, content)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, json.JSONDecodeError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(1)