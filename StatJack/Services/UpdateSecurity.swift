import CryptoKit
import Foundation

struct UpdateManifest: Codable, Equatable, Sendable {
    let version: String
    let asset: String
    let sha256: String
    let bundleIdentifier: String
    let teamIdentifier: String
}

enum UpdateSecurityError: LocalizedError, Equatable {
    case versionMismatch
    case assetMismatch
    case bundleIdentifierMismatch
    case teamIdentifierMismatch
    case invalidChecksum
    case checksumMismatch

    var errorDescription: String? {
        switch self {
        case .versionMismatch:
            return "Update manifest version does not match the release."
        case .assetMismatch:
            return "Update manifest asset does not match the expected DMG."
        case .bundleIdentifierMismatch:
            return "Update manifest bundle identifier is invalid."
        case .teamIdentifierMismatch:
            return "Update publisher identity is invalid."
        case .invalidChecksum:
            return "Update manifest SHA-256 is invalid."
        case .checksumMismatch:
            return "Downloaded update failed SHA-256 verification."
        }
    }
}

enum UpdateSecurity {
    static let burakTeamIdentifier = "66K3EFBVB6"

    static func verify(
        manifest: UpdateManifest,
        artifactURL: URL,
        expectedVersion: String,
        expectedAsset: String,
        expectedBundleIdentifier: String,
        expectedTeamIdentifier: String = burakTeamIdentifier
    ) throws {
        try validate(manifest: manifest, expectedVersion: expectedVersion, expectedAsset: expectedAsset,
                     expectedBundleIdentifier: expectedBundleIdentifier, expectedTeamIdentifier: expectedTeamIdentifier)
        guard try sha256(of: artifactURL) == manifest.sha256.lowercased() else {
            throw UpdateSecurityError.checksumMismatch
        }
    }

    static func validate(manifest: UpdateManifest, expectedVersion: String, expectedAsset: String,
                         expectedBundleIdentifier: String, expectedTeamIdentifier: String = burakTeamIdentifier) throws {
        guard manifest.version == expectedVersion else {
            throw UpdateSecurityError.versionMismatch
        }
        guard manifest.asset == expectedAsset else {
            throw UpdateSecurityError.assetMismatch
        }
        guard manifest.bundleIdentifier == expectedBundleIdentifier else {
            throw UpdateSecurityError.bundleIdentifierMismatch
        }
        guard manifest.teamIdentifier == expectedTeamIdentifier else {
            throw UpdateSecurityError.teamIdentifierMismatch
        }

        let expectedHash = manifest.sha256.lowercased()
        guard expectedHash.utf8.count == 64, expectedHash.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw UpdateSecurityError.invalidChecksum
        }
    }

    static func sha256(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    static func launchInstaller(
        parentPID: Int32,
        dmgURL: URL,
        targetURL: URL,
        expectedBundleIdentifier: String,
        expectedVersion: String,
        appBundleName: String,
        executableName: String,
        expectedSHA256: String
    ) throws -> Process {
        let workDirectory = dmgURL.deletingLastPathComponent()
        let scriptURL = workDirectory.appendingPathComponent("install-update.sh")
        try installerScript.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: scriptURL.path
        )

        let process = Process()
        let lock = targetURL.deletingLastPathComponent().appendingPathComponent(".StatJack.install.lock")
        process.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
        process.arguments = [
            "-s", "-t", "0", lock.path, scriptURL.path,
            String(parentPID),
            dmgURL.path,
            targetURL.path,
            expectedBundleIdentifier,
            expectedVersion,
            appBundleName,
            executableName,
            burakTeamIdentifier,
            expectedSHA256,
            workDirectory.path,
        ]
        try process.run()
        return process
    }

    private static let installerScript = #"""
    #!/bin/bash
    set -uo pipefail
    umask 077

    PARENT_PID="$1"
    DMG="$2"
    TARGET="$3"
    EXPECTED_BUNDLE_ID="$4"
    EXPECTED_VERSION="$5"
    APP_BUNDLE_NAME="$6"
    EXECUTABLE_NAME="$7"
    EXPECTED_TEAM_ID="$8"
    EXPECTED_SHA256="$9"
    shift 9
    WORK_DIR="$1"

    LOG="$WORK_DIR/install.log"
    MOUNT_POINT="$WORK_DIR/mount"
    TARGET_PARENT="$(/usr/bin/dirname "$TARGET")"
    STAGING_ROOT=""
    STAGED_APP=""
    ORIGINAL_ID=""
    NEW_ID=""
    PARENT_EXITED=0
    COMMITTED=0
    MOUNT_ATTACHED=0

    exec >"$LOG" 2>&1

    cleanup_mount() {
        if [ "$MOUNT_ATTACHED" = "1" ]; then
            /usr/bin/hdiutil detach "$MOUNT_POINT" -quiet -force 2>/dev/null || true
            MOUNT_ATTACHED=0
        fi
        /bin/rmdir "$MOUNT_POINT" 2>/dev/null || true
    }

    bundle_id_on_disk() {
        /usr/bin/stat -f '%d:%i' "$1" 2>/dev/null
    }

    rollback() {
        # After a swap, this transaction's staging path is the only backup.
        local target_id backup_id
        local BACKUP_APP="$STAGED_APP"
        target_id=$(bundle_id_on_disk "$TARGET") || return 1
        if [ "$target_id" = "$ORIGINAL_ID" ]; then return 0; fi
        [ -n "$NEW_ID" ] && [ "$target_id" = "$NEW_ID" ] || return 1
        backup_id=$(bundle_id_on_disk "$BACKUP_APP") || return 1
        [ "$backup_id" = "$ORIGINAL_ID" ] || return 1
        "$TARGET/Contents/MacOS/StatJackSwap" "$TARGET" "$BACKUP_APP" || return 1
        [ "$(bundle_id_on_disk "$TARGET")" = "$ORIGINAL_ID" ]
    }

    finish() {
        trap - EXIT
        trap '' HUP INT TERM
        cleanup_mount
        if [ "$COMMITTED" = 1 ]; then
            /bin/rm -rf "$STAGING_ROOT"
            /bin/rm -rf "$WORK_DIR"
        elif [ -n "$STAGING_ROOT" ]; then
            if rollback; then
                /bin/rm -rf "$STAGING_ROOT"
                if [ "$PARENT_EXITED" = 1 ]; then /usr/bin/open "$TARGET" || true; fi
            else
                echo "[install] Recovery needed. Copies retained in $STAGING_ROOT"
            fi
        fi
    }

    fail() {
        echo "[install] error: $*"
        printf '%s\n' "$*" > "$WORK_DIR/error"
        exit 1
    }

    trap 'finish' EXIT
    trap 'exit 1' HUP INT TERM
    ORIGINAL_ID=$(bundle_id_on_disk "$TARGET") || fail "Installed app missing"
    STAGING_ROOT=$(/usr/bin/mktemp -d "$TARGET_PARENT/.StatJack.update.XXXXXXXX") || fail "Unable to stage in Applications"
    STAGED_APP="$STAGING_ROOT/$APP_BUNDLE_NAME"

    verify_app() {
        local app="$1"
        local info="$app/Contents/Info.plist"
        local executable="$app/Contents/MacOS/$EXECUTABLE_NAME"
        local bundle_id version details team requirement

        [ -d "$app" ] || fail "app not found: $app"
        bundle_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$info" 2>/dev/null || true)
        version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$info" 2>/dev/null || true)
        [ "$bundle_id" = "$EXPECTED_BUNDLE_ID" ] || fail "bundle id mismatch"
        [ "$version" = "$EXPECTED_VERSION" ] || fail "version mismatch"
        [ -x "$executable" ] || fail "expected executable is missing"

        /usr/bin/codesign --verify --deep --strict --verbose=2 "$app" || fail "strict app signature verification failed"
        details=$(/usr/bin/codesign -dv --verbose=4 "$app" 2>&1) || fail "could not read app signature"
        team=$(printf '%s\n' "$details" | /usr/bin/sed -n 's/^TeamIdentifier=//p' | /usr/bin/tail -1)
        [ "$team" = "$EXPECTED_TEAM_ID" ] || fail "app TeamIdentifier mismatch"
        requirement="=identifier \"$EXPECTED_BUNDLE_ID\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$EXPECTED_TEAM_ID\""
        /usr/bin/codesign --verify --deep --strict -R "$requirement" "$app" || fail "designated requirement failed"
        /usr/sbin/spctl --assess --type execute --verbose=4 "$app" || fail "Gatekeeper rejected app"
    }

    ACTUAL_SHA256=$(/usr/bin/shasum -a 256 "$DMG" | /usr/bin/awk '{print $1}') || fail "could not hash DMG"
    [ "$ACTUAL_SHA256" = "$EXPECTED_SHA256" ] || fail "DMG SHA-256 mismatch"

    /usr/bin/codesign --verify --strict -R "=anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"66K3EFBVB6\"" --verbose=2 "$DMG" || fail "strict DMG signature verification failed"
    DMG_DETAILS=$(/usr/bin/codesign -dv --verbose=4 "$DMG" 2>&1) || fail "could not read DMG signature"
    DMG_TEAM=$(printf '%s\n' "$DMG_DETAILS" | /usr/bin/sed -n 's/^TeamIdentifier=//p' | /usr/bin/tail -1)
    [ "$DMG_TEAM" = "$EXPECTED_TEAM_ID" ] || fail "DMG TeamIdentifier mismatch"
    /usr/sbin/spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG" || fail "Gatekeeper rejected DMG"

    /bin/mkdir -p "$MOUNT_POINT" || fail "could not create mount point"
    MOUNT_ATTACHED=1
    /usr/bin/hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$MOUNT_POINT" "$DMG" || fail "could not mount DMG"

    SOURCE_APP="$MOUNT_POINT/$APP_BUNDLE_NAME"
    verify_app "$SOURCE_APP"

    /usr/bin/ditto "$SOURCE_APP" "$STAGED_APP" || fail "could not stage app"
    verify_app "$STAGED_APP"

    [ -x "$STAGED_APP/Contents/MacOS/StatJackSwap" ] || fail "Missing update helper"
    NEW_ID=$(bundle_id_on_disk "$STAGED_APP") || fail "Could not identify the staged app"
    current_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$TARGET/Contents/Info.plist") || fail "Could not read current version"
    /usr/bin/awk -v old="$current_version" -v new="$EXPECTED_VERSION" 'BEGIN {
        if (split(old,a,"[.]") != 3 || split(new,b,"[.]") != 3) exit 1
        for (i = 1; i <= 3; i++) {
            if (a[i] !~ /^[0-9]+$/ || b[i] !~ /^[0-9]+$/) exit 1
            if (a[i]+0 != b[i]+0) exit (a[i]+0 < b[i]+0 ? 0 : 1)
        }
        exit 1
    }' || fail "This update is no longer newer than the installed app"

    # Keep the current app open through staging and all signature checks.
    /usr/bin/touch "$WORK_DIR/ready" || fail "Unable to signal readiness"
    for _ in $(/usr/bin/seq 1 150); do
        /bin/kill -0 "$PARENT_PID" 2>/dev/null || break
        /bin/sleep 0.1
    done
    /bin/kill -0 "$PARENT_PID" 2>/dev/null && fail "StatJack did not quit"
    PARENT_EXITED=1
    [ "$(bundle_id_on_disk "$TARGET")" = "$ORIGINAL_ID" ] || fail "The installed app changed"
    "$STAGED_APP/Contents/MacOS/StatJackSwap" "$TARGET" "$STAGED_APP" || fail "Could not exchange apps"

    installed_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$TARGET/Contents/Info.plist") || fail "could not read installed version"
    [ "$installed_version" = "$EXPECTED_VERSION" ] || fail "installed version mismatch"
    nonce="${WORK_DIR##*/statjack-update-}"
    /usr/bin/open -n "$TARGET" --args --statjack-update "$nonce"
    receipt="$WORK_DIR/started"
    for ((i=0; i<60; i++)); do
        [[ -f "$receipt" ]] && break
        /bin/sleep 0.5
    done
    [[ -f "$receipt" && ! -L "$receipt" ]] || exit 1
    { read -r token; read -r version; IFS= read -r path; read -r pid; } < "$receipt"
    [[ "$token" == "$nonce" && "$version" == "$EXPECTED_VERSION" && "$path" == "$TARGET" ]] || exit 1
    [[ "$pid" =~ ^[1-9][0-9]*$ && "$pid" != "$PARENT_PID" ]] || exit 1
    # Require a stable process at the installed path.
    confirmedPID="$pid"
    /usr/sbin/lsof -nP -a -p "$pid" -d txt "$TARGET/Contents/MacOS/$EXECUTABLE_NAME" >/dev/null 2>&1 || exit 1
    for ((i=0; i<=10; i++)); do
        [[ "$(/bin/ps -ww -p "$confirmedPID" -o comm=)" == "$TARGET/Contents/MacOS/$EXECUTABLE_NAME" ]] || exit 1
        /bin/sleep 0.5
    done

    COMMITTED=1
    trap - EXIT
    finish
    exit 0
    """#
}
