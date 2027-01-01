# Copyright 2026 Dennis Logghe
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Unit tests for scripts/release-ui.py's version-bump, platform-resolution, and artifact
packaging logic.

No network access, no `flutter` invocation -- these exercise only the local pubspec.yaml
read/validate/rewrite path, the host-OS-to-buildable-platform mapping, and
`_package_artifact` against throwaway fake fixtures. `build_platform`/`build_all`
themselves (which shell out to `flutter build`) are intentionally not unit-tested here;
task-06 exercises them for real, for the platforms this CI/dev host can actually build.
"""

import importlib.util
import sys
from pathlib import Path

import pytest

_REPO_ROOT = Path(__file__).resolve().parents[2]
_RELEASE_UI_SCRIPT = _REPO_ROOT / "scripts" / "release-ui.py"

_spec = importlib.util.spec_from_file_location("release_ui", _RELEASE_UI_SCRIPT)
release_ui = importlib.util.module_from_spec(_spec)
sys.modules["release_ui"] = release_ui
_spec.loader.exec_module(release_ui)


def _make_fake_pubspec(tmp_path: Path, version: str) -> Path:
    pubspec_path = tmp_path / "pubspec.yaml"
    pubspec_path.write_text(
        f"name: artalized_ui\ndescription: fake\nversion: {version}\n\nenvironment:\n  sdk: ^3.11.1\n",
        encoding="utf-8",
    )
    return pubspec_path


class TestValidateVersion:
    @pytest.mark.parametrize("version", ["1.0.0", "1.0.0+1", "0.1.0+42", "10.20.30+400"])
    def test_accepts_valid_flutter_versions(self, version):
        release_ui.validate_version(version)  # does not raise

    @pytest.mark.parametrize(
        "version", ["v1.0.0", "1.0", "1.0.0-rc1", "1.0.0+", "not-a-version", ""]
    )
    def test_rejects_invalid_versions(self, version):
        with pytest.raises(release_ui.ReleaseUiError):
            release_ui.validate_version(version)


class TestReadWriteVersion:
    def test_reads_the_current_version(self, tmp_path):
        pubspec_path = _make_fake_pubspec(tmp_path, "1.0.0+1")
        assert release_ui.read_version(pubspec_path) == "1.0.0+1"

    def test_write_then_read_round_trips(self, tmp_path):
        pubspec_path = _make_fake_pubspec(tmp_path, "1.0.0+1")
        release_ui.write_version("1.1.0+2", pubspec_path)
        assert release_ui.read_version(pubspec_path) == "1.1.0+2"

    def test_write_preserves_the_rest_of_the_file(self, tmp_path):
        pubspec_path = _make_fake_pubspec(tmp_path, "1.0.0+1")
        release_ui.write_version("1.1.0+2", pubspec_path)
        content = pubspec_path.read_text(encoding="utf-8")
        assert "name: artalized_ui" in content
        assert "sdk: ^3.11.1" in content


class TestBumpVersion:
    def test_rewrites_the_version(self, tmp_path):
        pubspec_path = _make_fake_pubspec(tmp_path, "1.0.0+1")
        release_ui.bump_version("1.1.0+2", pubspec_path)
        assert release_ui.read_version(pubspec_path) == "1.1.0+2"

    def test_is_idempotent_when_already_at_target_version(self, tmp_path):
        pubspec_path = _make_fake_pubspec(tmp_path, "1.0.0+1")
        release_ui.bump_version("1.0.0+1", pubspec_path)  # no-op, must not raise
        assert release_ui.read_version(pubspec_path) == "1.0.0+1"

    def test_invalid_version_leaves_the_file_untouched(self, tmp_path):
        pubspec_path = _make_fake_pubspec(tmp_path, "1.0.0+1")
        with pytest.raises(release_ui.ReleaseUiError):
            release_ui.bump_version("not-a-version", pubspec_path)
        assert release_ui.read_version(pubspec_path) == "1.0.0+1"


class TestBuildablePlatforms:
    def test_linux_host_can_build_linux_web_and_android(self):
        assert release_ui.buildable_platforms(host="Linux") == ["linux", "web", "android"]

    def test_darwin_host_can_build_macos_ios_web_and_android(self):
        platforms = set(release_ui.buildable_platforms(host="Darwin"))
        assert platforms == {"macos", "ios", "web", "android"}

    def test_windows_host_can_build_windows_web_and_android(self):
        platforms = set(release_ui.buildable_platforms(host="Windows"))
        assert platforms == {"windows", "web", "android"}

    def test_unrecognized_host_can_build_nothing(self):
        assert release_ui.buildable_platforms(host="Plan9") == []


class TestResolvePlatforms:
    def test_defaults_to_every_platform_the_host_can_build(self):
        # pylint: disable=protected-access
        assert release_ui._resolve_platforms(None, "Linux") == ["linux", "web", "android"]

    def test_accepts_an_explicit_buildable_subset(self):
        assert release_ui._resolve_platforms(["linux"], "Linux") == ["linux"]

    def test_rejects_an_unknown_platform_name(self):
        with pytest.raises(release_ui.ReleaseUiError, match="unknown platform"):
            release_ui._resolve_platforms(["nintendo64"], "Linux")

    def test_rejects_a_platform_this_host_cannot_build(self):
        with pytest.raises(release_ui.ReleaseUiError, match="cannot build"):
            release_ui._resolve_platforms(["windows"], "Linux")


class TestPackageArtifact:
    """`flutter build ipa` writes the .ipa file inside a build/ios/ipa/ directory rather than
    at a fixed literal path (the filename depends on the Xcode scheme/export options), so
    _package_artifact must locate it rather than treating the directory itself as the
    artifact. See REQ-UI-073 review finding bug-001.
    """

    def test_copies_a_single_file_artifact_directly(self, tmp_path):
        built_file = tmp_path / "app-release.aab"
        built_file.write_bytes(b"fake-aab")
        dest_dir = tmp_path / "dist"
        dest_dir.mkdir()

        packaged = release_ui._package_artifact(built_file, dest_dir, "artalized_ui-1.0.0-android.aab")

        assert packaged == dest_dir / "artalized_ui-1.0.0-android.aab"
        assert packaged.read_bytes() == b"fake-aab"

    def test_a_linux_bundle_without_its_launcher_is_refused(self, tmp_path):
        bundle = tmp_path / "bundle"
        (bundle / "share" / "artalized-ui").mkdir(parents=True)
        for script in ("launcher.sh", "install-version.sh"):
            with pytest.raises(release_ui.ReleaseUiError, match=script):
                release_ui._package_artifact(bundle, tmp_path, "artalized_ui-1.0.0-linux-x64.tar.gz")
            (bundle / "share" / "artalized-ui" / script).touch(mode=0o755)

        assert release_ui._package_artifact(bundle, tmp_path, "artalized_ui-1.0.0-linux-x64.tar.gz").is_file()

    def test_a_linux_bundle_that_needs_newer_system_libraries_is_refused_for_a_release(self, tmp_path, capsys):
        library = tmp_path / "lib" / "libplugin.so"
        library.parent.mkdir()
        (tmp_path / "artalized_ui").write_bytes(b"\x7fELF\0GLIBC_2.34\0GLIBC_2.2.5\0")

        library.write_bytes(b"\x7fELF\0GLIBC_2.35\0GLIBCXX_3.4.30\0")
        release_ui.check_linux_library_versions(publishable=True, bundle=tmp_path)
        assert capsys.readouterr().err == ""

        library.write_bytes(b"\x7fELF\0GLIBC_2.38\0GLIBCXX_3.4.32\0")
        with pytest.raises(release_ui.ReleaseUiError, match="libplugin.so needs GLIBC_2.38"):
            release_ui.check_linux_library_versions(publishable=True, bundle=tmp_path)
        release_ui.check_linux_library_versions(publishable=False, bundle=tmp_path)
        assert "GLIBCXX_3.4.32" in capsys.readouterr().err

    def test_locates_the_ipa_file_inside_the_build_output_directory(self, tmp_path):
        ipa_dir = tmp_path / "build" / "ios" / "ipa"
        ipa_dir.mkdir(parents=True)
        (ipa_dir / "artalized_ui.ipa").write_bytes(b"fake-ipa")
        dest_dir = tmp_path / "dist"
        dest_dir.mkdir()

        packaged = release_ui._package_artifact(ipa_dir, dest_dir, "artalized_ui-1.0.0-ios.ipa")

        assert packaged == dest_dir / "artalized_ui-1.0.0-ios.ipa"
        assert packaged.read_bytes() == b"fake-ipa"

    def test_raises_when_the_ipa_directory_has_no_ipa_file(self, tmp_path):
        ipa_dir = tmp_path / "build" / "ios" / "ipa"
        ipa_dir.mkdir(parents=True)
        dest_dir = tmp_path / "dist"
        dest_dir.mkdir()

        with pytest.raises(release_ui.ReleaseUiError, match="found 0"):
            release_ui._package_artifact(ipa_dir, dest_dir, "artalized_ui-1.0.0-ios.ipa")

    def test_raises_when_the_ipa_directory_has_multiple_ipa_files(self, tmp_path):
        ipa_dir = tmp_path / "build" / "ios" / "ipa"
        ipa_dir.mkdir(parents=True)
        (ipa_dir / "first.ipa").write_bytes(b"fake-ipa-1")
        (ipa_dir / "second.ipa").write_bytes(b"fake-ipa-2")
        dest_dir = tmp_path / "dist"
        dest_dir.mkdir()

        with pytest.raises(release_ui.ReleaseUiError, match="found 2"):
            release_ui._package_artifact(ipa_dir, dest_dir, "artalized_ui-1.0.0-ios.ipa")


class TestResolveVersion:
    """The client carries its own SemVer; the build number is the Android versionCode."""

    def test_omitted_version_keeps_the_current_one(self, tmp_path):
        pubspec_path = _make_fake_pubspec(tmp_path, "0.1.0+7")
        assert release_ui.resolve_version(None, pubspec_path) == "0.1.0+7"

    def test_version_without_a_build_number_keeps_the_current_one(self, tmp_path):
        pubspec_path = _make_fake_pubspec(tmp_path, "0.1.0+7")
        assert release_ui.resolve_version("0.2.0", pubspec_path) == "0.2.0+7"

    def test_explicit_build_number_is_honoured(self, tmp_path):
        pubspec_path = _make_fake_pubspec(tmp_path, "0.1.0+7")
        assert release_ui.resolve_version("1.0.0+9", pubspec_path) == "1.0.0+9"

    def test_a_lower_build_number_is_refused(self, tmp_path):
        pubspec_path = _make_fake_pubspec(tmp_path, "0.1.0+7")
        with pytest.raises(release_ui.ReleaseUiError, match="never goes backwards"):
            release_ui.resolve_version("0.2.0+6", pubspec_path)

    def test_writing_a_version_preserves_the_rest_of_the_pubspec(self, tmp_path):
        pubspec_path = _make_fake_pubspec(tmp_path, "0.1.0+7")
        release_ui.write_version("0.2.0+7", pubspec_path)
        assert pubspec_path.read_text(encoding="utf-8").endswith("version: 0.2.0+7\n\nenvironment:\n  sdk: ^3.11.1\n")

    def test_the_real_pubspec_holds_a_valid_version(self):
        release_ui.validate_version(release_ui.read_version())


class TestCheckTag:
    def test_matching_tag_is_accepted(self, tmp_path):
        pubspec_path = _make_fake_pubspec(tmp_path, "0.3.1+12")
        assert release_ui.check_tag("v0.3.1", pubspec_path) == "0.3.1"

    @pytest.mark.parametrize("tag", ["v0.3.0", "0.3.1", "v0.3.1+12", "ui-v0.3.1"])
    def test_disagreeing_tag_is_refused_naming_the_version(self, tmp_path, tag):
        pubspec_path = _make_fake_pubspec(tmp_path, "0.3.1+12")
        with pytest.raises(release_ui.ReleaseUiError, match="0.3.1"):
            release_ui.check_tag(tag, pubspec_path)


class TestReleaseCredentials:
    _SIGNING = {
        "ARTALIZED_ANDROID_KEYSTORE_PASSWORD": "x",
        "ARTALIZED_ANDROID_KEY_ALIAS": "x",
        "ARTALIZED_ANDROID_KEY_PASSWORD": "x",
    }

    def test_missing_client_secret_is_refused(self):
        with pytest.raises(release_ui.ReleaseUiError, match="GOOGLE_CLIENT_SECRET"):
            release_ui.require_release_credentials(["linux"], {})

    def test_desktop_build_needs_only_the_client_secret(self):
        release_ui.require_release_credentials(["linux", "web"], {"GOOGLE_CLIENT_SECRET": "s"})

    def test_android_build_needs_every_signing_variable(self):
        with pytest.raises(release_ui.ReleaseUiError) as raised:
            release_ui.require_release_credentials(["android"], {"GOOGLE_CLIENT_SECRET": "s"})
        for name in release_ui.ANDROID_SIGNING_VARIABLES:
            assert name in str(raised.value)

    def test_android_keystore_path_must_name_a_file(self, tmp_path):
        environ = {"GOOGLE_CLIENT_SECRET": "s", "ARTALIZED_ANDROID_KEYSTORE_PATH": str(tmp_path / "missing.p12")}
        with pytest.raises(release_ui.ReleaseUiError, match="names no file"):
            release_ui.require_release_credentials(["android"], {**environ, **self._SIGNING})

    def test_complete_android_credentials_pass(self, tmp_path):
        keystore = tmp_path / "release.p12"
        keystore.write_bytes(b"k")
        environ = {"GOOGLE_CLIENT_SECRET": "s", "ARTALIZED_ANDROID_KEYSTORE_PATH": str(keystore)}
        release_ui.require_release_credentials(["android"], {**environ, **self._SIGNING})

    def test_refusal_never_echoes_a_value(self):
        with pytest.raises(release_ui.ReleaseUiError) as raised:
            release_ui.require_release_credentials(["android"], {"GOOGLE_CLIENT_SECRET": "GOCSPX-secret"})
        assert "GOCSPX-secret" not in str(raised.value)


class TestBuildSteps:
    def test_android_builds_the_bundle_and_an_installable_apk(self):
        targets = [step.flutter_target for step in release_ui._BUILD_TARGETS["android"]]
        assert targets == ["appbundle", "apk"]


class TestBuildCommitEmbedding:
    def test_environment_commit_wins(self, monkeypatch, tmp_path):
        monkeypatch.setenv("ARTALIZED_BUILD_COMMIT", "abc1234")
        assert release_ui.resolve_build_commit(tmp_path) == "abc1234"

    def test_falls_back_to_unknown_without_environment_or_git(self, monkeypatch, tmp_path):
        monkeypatch.delenv("ARTALIZED_BUILD_COMMIT", raising=False)
        monkeypatch.setenv("GIT_DIR", "/nonexistent")
        assert release_ui.resolve_build_commit(tmp_path) == "unknown"

    def test_blank_environment_commit_is_ignored(self, monkeypatch, tmp_path):
        monkeypatch.setenv("ARTALIZED_BUILD_COMMIT", "   ")
        monkeypatch.setenv("GIT_DIR", "/nonexistent")
        assert release_ui.resolve_build_commit(tmp_path) == "unknown"

    def test_every_flutter_build_receives_the_commit_define(self, monkeypatch, tmp_path):
        from unittest.mock import patch

        monkeypatch.setenv("ARTALIZED_BUILD_COMMIT", "abc1234")
        commands = []

        def _fake_run(command, **kwargs):
            commands.append(command)
            raise release_ui.ReleaseUiError("stop after capturing the command")

        with patch.object(release_ui.subprocess, "run", side_effect=_fake_run):
            with pytest.raises(release_ui.ReleaseUiError):
                release_ui.build_platform("web", tmp_path)
        assert "--dart-define=ARTALIZED_BUILD_COMMIT=abc1234" in commands[0]
        assert f"--dart-define=ARTALIZED_BUILD_VERSION={release_ui.read_version()}" in commands[0]
        assert commands[0][:3] == ["flutter", "build", "web"]


class TestGoogleClientSecretHandling:
    """The secret reaches `flutter build` through a dart-define file, never argv."""

    _SECRET = "s3cr3t-value-for-the-test"

    def _capture_build(self, monkeypatch, tmp_path, returncode=0, stderr=""):
        from types import SimpleNamespace
        from unittest.mock import patch

        captured = {}

        def _fake_run(command, **kwargs):
            captured["command"] = command
            define_arguments = [a for a in command if a.startswith("--dart-define-from-file=")]
            if define_arguments:
                define_path = Path(define_arguments[0].split("=", 1)[1])
                captured["define_path"] = define_path
                captured["define_content"] = define_path.read_text(encoding="utf-8")
                captured["define_mode"] = define_path.stat().st_mode & 0o777
            return SimpleNamespace(returncode=returncode, stdout="", stderr=stderr)

        with patch.object(release_ui.subprocess, "run", side_effect=_fake_run):
            try:
                release_ui.build_platform("web", tmp_path)
            except release_ui.ReleaseUiError as error:
                captured["error"] = str(error)
        return captured

    def test_the_secret_is_passed_in_a_private_define_file_not_on_the_command_line(self, monkeypatch, tmp_path):
        import json

        monkeypatch.setenv("GOOGLE_CLIENT_SECRET", self._SECRET)
        captured = self._capture_build(monkeypatch, tmp_path, returncode=1)
        assert self._SECRET not in " ".join(captured["command"])
        assert json.loads(captured["define_content"]) == {"GOOGLE_CLIENT_SECRET": self._SECRET}
        assert captured["define_mode"] == 0o600

    @pytest.mark.parametrize("platform_name", ["linux", "web", "android"])
    def test_every_build_of_a_released_platform_receives_the_secret(self, monkeypatch, tmp_path, platform_name):
        from types import SimpleNamespace

        commands = []
        monkeypatch.setenv("GOOGLE_CLIENT_SECRET", self._SECRET)
        monkeypatch.setattr(
            release_ui.subprocess,
            "run",
            lambda command, **kwargs: commands.append(command) or SimpleNamespace(returncode=1, stdout="", stderr=""),
        )
        for step in release_ui._BUILD_TARGETS[platform_name]:
            with pytest.raises(release_ui.ReleaseUiError):
                release_ui._run_build_step(step, tmp_path)

        builds = [command for command in commands if command[0] == "flutter"]
        assert len(builds) == len(release_ui._BUILD_TARGETS[platform_name])
        for command in builds:
            assert any(argument.startswith("--dart-define-from-file=") for argument in command)
            assert self._SECRET not in " ".join(command)

    def test_the_define_file_is_outside_dist_and_removed_after_the_build(self, monkeypatch, tmp_path):
        monkeypatch.setenv("GOOGLE_CLIENT_SECRET", self._SECRET)
        dist_dir = tmp_path / "dist"
        captured = self._capture_build(monkeypatch, dist_dir, returncode=1)
        assert dist_dir not in captured["define_path"].parents
        assert not captured["define_path"].exists()
        assert not captured["define_path"].parent.exists()

    def test_a_build_failure_message_never_carries_the_secret(self, monkeypatch, tmp_path):
        monkeypatch.setenv("GOOGLE_CLIENT_SECRET", self._SECRET)
        captured = self._capture_build(monkeypatch, tmp_path, returncode=1, stderr=f"boom {self._SECRET} boom")
        assert self._SECRET not in captured["error"]
        assert "boom *** boom" in captured["error"]

    def test_a_missing_secret_adds_no_define_and_warns_naming_the_variable(self, monkeypatch, tmp_path, capsys):
        monkeypatch.delenv("GOOGLE_CLIENT_SECRET", raising=False)
        captured = self._capture_build(monkeypatch, tmp_path, returncode=1)
        assert not any(a.startswith("--dart-define-from-file=") for a in captured["command"])
        assert "GOOGLE_CLIENT_SECRET is not set" in capsys.readouterr().err

    def test_the_script_never_prints_the_secret(self, monkeypatch, tmp_path, capsys):
        monkeypatch.setenv("GOOGLE_CLIENT_SECRET", self._SECRET)
        self._capture_build(monkeypatch, tmp_path, returncode=1)
        output = capsys.readouterr()
        assert self._SECRET not in output.out + output.err
