/// Errors surfaced by the local archive reader. They all extend [AppException]
/// so screens can show `errorText(error)` like other user-facing failures, but
/// keep the failure kind so the extraction dialog can decide whether retrying
/// with another password makes sense.
library;

import '../core/json.dart';

class ArchiveUnsupportedException extends AppException {
  const ArchiveUnsupportedException(super.message);
}

class ArchiveCorruptedException extends AppException {
  const ArchiveCorruptedException(super.message);
}

class ArchivePasswordException extends AppException {
  const ArchivePasswordException(super.message);
}
