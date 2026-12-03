#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
validation_dir="$(mktemp -d "${TMPDIR:-/tmp}/sauvilo-validation.XXXXXX")"
trap 'rm -rf "$validation_dir"' EXIT
core_files=(Sources/Sillage/{Models,CoreModels,AppModel,ArchiveCrypto,BackupEngine,BackupTransaction,FileTransfer,AppleSources,CloudProviders,PhotoIdentityStore,PortableManifest,RemindersSources,NotesSources,MailSources,SafariBookmarksSource,GuidedExportValidator,RestoreCatalog}.swift)
run_check() {
    local test_file="$1"
    shift
    swiftc -swift-version 5 -warnings-as-errors "${core_files[@]}" "$test_file" -o "$validation_dir/check"
    "$validation_dir/check" "$@"
}
run_check Packaging/Smoke.swift
run_check Packaging/CoreV1Smoke.swift
run_check Packaging/Validation/RemindersSmoke.swift
run_check Packaging/Validation/NotesSmoke.swift
run_check Packaging/Validation/AppleExtendedSmoke.swift
run_check Packaging/Validation/SensitiveSourceSmoke.swift
run_check Packaging/CalendarSmoke.swift "$validation_dir/calendar-legacy.ics"
run_check Packaging/Validation/CalendarV1Smoke.swift "$validation_dir/calendar-series.ics"
run_check Packaging/Validation/PhotoStagingSmoke.swift
run_check Packaging/Validation/LegacyPhotoGuardSmoke.swift
run_check Packaging/Validation/PortableManifestV1Smoke.swift "$validation_dir/portable"
swiftc -swift-version 5 -warnings-as-errors Sources/Sillage/PhotoIdentityStore.swift Packaging/IdentitySmoke.swift -o "$validation_dir/identity"
"$validation_dir/identity" test "$validation_dir/identities/Registry.json"
