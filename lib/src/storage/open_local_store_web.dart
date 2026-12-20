import 'indexed_db_local_store.dart';
import 'local_store.dart';

Future<LocalStore> openLocalStore(String name) =>
    IndexedDbLocalStore.open(name);

/// Deletes the store [name], which must be closed.
Future<void> deleteLocalStore(String name) => IndexedDbLocalStore.drop(name);
