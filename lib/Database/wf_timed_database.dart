// Build 99 (owner 24 Nov): the database can no longer hang the app.
//
// Prod 23 Nov (INDUG1 EMP-0003 + 3 more phones, build 92): from about 09:30 the phone sent no POST at all for
// hours — clock-in stuck on "Please wait…", the 18:00 automatic clock-out never sent — while GETs worked. Every
// path that touches the local database (scheduler, heartbeat's pending counts, clock-in row) waited forever:
// the UI and the background engine share ONE native connection (sqflite singleInstance), and when one engine
// stalls inside a call or a transaction, every later call queues behind it with no time limit.
//
// [WfTimedDatabase] wraps the connection: each call has a time limit. When one is exceeded the call fails
// (callers already treat a DB error as "try again on the next run") and [onStuck] tells DBHelper to drop this
// connection, so the next call opens a separate one ([DBHelper] uses singleInstance: false after that).
// Normal waits are short: busy_timeout is 5 s, so a locked write fails in ~5 s long before these limits.

import 'dart:async';

import 'package:sqflite_sqlcipher/sqflite.dart';

class WfTimedDatabase implements Database {
  final Database inner;
  final void Function(String what) onStuck;

  /// A single statement / query / batch.
  static Duration opLimit = const Duration(seconds: 20);

  /// A whole transaction (several statements plus the caller's own work between them).
  static Duration txnLimit = const Duration(seconds: 45);

  WfTimedDatabase(this.inner, this.onStuck);

  Future<T> _t<T>(Future<T> f, String what, [Duration? limit]) =>
      f.timeout(limit ?? opLimit, onTimeout: () {
        onStuck(what);
        throw TimeoutException('database $what took longer than ${(limit ?? opLimit).inSeconds} s');
      });

  @override
  String get path => inner.path;

  @override
  bool get isOpen => inner.isOpen;

  @override
  Database get database => this;

  // closing a stuck connection could wait forever too — never longer than the limit
  @override
  Future<void> close() => inner.close().timeout(opLimit, onTimeout: () {});

  @override
  Future<T> transaction<T>(Future<T> Function(Transaction txn) action, {bool? exclusive}) =>
      _t(inner.transaction(action, exclusive: exclusive), 'transaction', txnLimit);

  @override
  Future<T> readTransaction<T>(Future<T> Function(Transaction txn) action) =>
      _t(inner.readTransaction(action), 'readTransaction', txnLimit);

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) => _t(inner.execute(sql, arguments), 'execute');

  @override
  Future<int> rawInsert(String sql, [List<Object?>? arguments]) => _t(inner.rawInsert(sql, arguments), 'rawInsert');

  @override
  Future<int> insert(String table, Map<String, Object?> values,
          {String? nullColumnHack, ConflictAlgorithm? conflictAlgorithm}) =>
      _t(inner.insert(table, values, nullColumnHack: nullColumnHack, conflictAlgorithm: conflictAlgorithm), 'insert');

  @override
  Future<List<Map<String, Object?>>> query(String table,
          {bool? distinct,
          List<String>? columns,
          String? where,
          List<Object?>? whereArgs,
          String? groupBy,
          String? having,
          String? orderBy,
          int? limit,
          int? offset}) =>
      _t(
          inner.query(table,
              distinct: distinct,
              columns: columns,
              where: where,
              whereArgs: whereArgs,
              groupBy: groupBy,
              having: having,
              orderBy: orderBy,
              limit: limit,
              offset: offset),
          'query');

  @override
  Future<List<Map<String, Object?>>> rawQuery(String sql, [List<Object?>? arguments]) =>
      _t(inner.rawQuery(sql, arguments), 'rawQuery');

  @override
  Future<QueryCursor> rawQueryCursor(String sql, List<Object?>? arguments, {int? bufferSize}) =>
      _t(inner.rawQueryCursor(sql, arguments, bufferSize: bufferSize), 'rawQueryCursor');

  @override
  Future<QueryCursor> queryCursor(String table,
          {bool? distinct,
          List<String>? columns,
          String? where,
          List<Object?>? whereArgs,
          String? groupBy,
          String? having,
          String? orderBy,
          int? limit,
          int? offset,
          int? bufferSize}) =>
      _t(
          inner.queryCursor(table,
              distinct: distinct,
              columns: columns,
              where: where,
              whereArgs: whereArgs,
              groupBy: groupBy,
              having: having,
              orderBy: orderBy,
              limit: limit,
              offset: offset,
              bufferSize: bufferSize),
          'queryCursor');

  @override
  Future<int> rawUpdate(String sql, [List<Object?>? arguments]) => _t(inner.rawUpdate(sql, arguments), 'rawUpdate');

  @override
  Future<int> update(String table, Map<String, Object?> values,
          {String? where, List<Object?>? whereArgs, ConflictAlgorithm? conflictAlgorithm}) =>
      _t(inner.update(table, values, where: where, whereArgs: whereArgs, conflictAlgorithm: conflictAlgorithm),
          'update');

  @override
  Future<int> rawDelete(String sql, [List<Object?>? arguments]) => _t(inner.rawDelete(sql, arguments), 'rawDelete');

  @override
  Future<int> delete(String table, {String? where, List<Object?>? whereArgs}) =>
      _t(inner.delete(table, where: where, whereArgs: whereArgs), 'delete');

  @override
  Batch batch() => _TimedBatch(inner.batch(), this);

  @override
  // ignore: deprecated_member_use
  Future<T> devInvokeMethod<T>(String method, [Object? arguments]) => inner.devInvokeMethod(method, arguments);

  @override
  // ignore: deprecated_member_use
  Future<T> devInvokeSqlMethod<T>(String method, String sql, [List<Object?>? arguments]) =>
      // ignore: deprecated_member_use
      inner.devInvokeSqlMethod(method, sql, arguments);
}

/// A batch built on [WfTimedDatabase]: building is unchanged, commit / apply have the time limit.
class _TimedBatch implements Batch {
  final Batch b;
  final WfTimedDatabase db;
  _TimedBatch(this.b, this.db);

  @override
  Future<List<Object?>> commit({bool? exclusive, bool? noResult, bool? continueOnError}) =>
      db._t(b.commit(exclusive: exclusive, noResult: noResult, continueOnError: continueOnError), 'batch',
          WfTimedDatabase.txnLimit);

  @override
  Future<List<Object?>> apply({bool? noResult, bool? continueOnError}) =>
      db._t(b.apply(noResult: noResult, continueOnError: continueOnError), 'batch');

  @override
  int get length => b.length;

  @override
  void rawInsert(String sql, [List<Object?>? arguments]) => b.rawInsert(sql, arguments);

  @override
  void insert(String table, Map<String, Object?> values,
          {String? nullColumnHack, ConflictAlgorithm? conflictAlgorithm}) =>
      b.insert(table, values, nullColumnHack: nullColumnHack, conflictAlgorithm: conflictAlgorithm);

  @override
  void rawUpdate(String sql, [List<Object?>? arguments]) => b.rawUpdate(sql, arguments);

  @override
  void update(String table, Map<String, Object?> values,
          {String? where, List<Object?>? whereArgs, ConflictAlgorithm? conflictAlgorithm}) =>
      b.update(table, values, where: where, whereArgs: whereArgs, conflictAlgorithm: conflictAlgorithm);

  @override
  void rawDelete(String sql, [List<Object?>? arguments]) => b.rawDelete(sql, arguments);

  @override
  void delete(String table, {String? where, List<Object?>? whereArgs}) =>
      b.delete(table, where: where, whereArgs: whereArgs);

  @override
  void execute(String sql, [List<Object?>? arguments]) => b.execute(sql, arguments);

  @override
  void query(String table,
          {bool? distinct,
          List<String>? columns,
          String? where,
          List<Object?>? whereArgs,
          String? groupBy,
          String? having,
          String? orderBy,
          int? limit,
          int? offset}) =>
      b.query(table,
          distinct: distinct,
          columns: columns,
          where: where,
          whereArgs: whereArgs,
          groupBy: groupBy,
          having: having,
          orderBy: orderBy,
          limit: limit,
          offset: offset);

  @override
  void rawQuery(String sql, [List<Object?>? arguments]) => b.rawQuery(sql, arguments);
}
