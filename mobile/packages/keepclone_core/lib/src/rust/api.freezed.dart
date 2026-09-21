// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'api.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$StoreEntry {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is StoreEntry);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'StoreEntry()';
}


}

/// @nodoc
class $StoreEntryCopyWith<$Res>  {
$StoreEntryCopyWith(StoreEntry _, $Res Function(StoreEntry) __);
}


/// Adds pattern-matching-related methods to [StoreEntry].
extension StoreEntryPatterns on StoreEntry {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( StoreEntry_Value value)?  value,TResult Function( StoreEntry_Failed value)?  failed,required TResult orElse(),}){
final _that = this;
switch (_that) {
case StoreEntry_Value() when value != null:
return value(_that);case StoreEntry_Failed() when failed != null:
return failed(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( StoreEntry_Value value)  value,required TResult Function( StoreEntry_Failed value)  failed,}){
final _that = this;
switch (_that) {
case StoreEntry_Value():
return value(_that);case StoreEntry_Failed():
return failed(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( StoreEntry_Value value)?  value,TResult? Function( StoreEntry_Failed value)?  failed,}){
final _that = this;
switch (_that) {
case StoreEntry_Value() when value != null:
return value(_that);case StoreEntry_Failed() when failed != null:
return failed(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( String? value)?  value,TResult Function( ShellStoreError failure)?  failed,required TResult orElse(),}) {final _that = this;
switch (_that) {
case StoreEntry_Value() when value != null:
return value(_that.value);case StoreEntry_Failed() when failed != null:
return failed(_that.failure);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( String? value)  value,required TResult Function( ShellStoreError failure)  failed,}) {final _that = this;
switch (_that) {
case StoreEntry_Value():
return value(_that.value);case StoreEntry_Failed():
return failed(_that.failure);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( String? value)?  value,TResult? Function( ShellStoreError failure)?  failed,}) {final _that = this;
switch (_that) {
case StoreEntry_Value() when value != null:
return value(_that.value);case StoreEntry_Failed() when failed != null:
return failed(_that.failure);case _:
  return null;

}
}

}

/// @nodoc


class StoreEntry_Value extends StoreEntry {
  const StoreEntry_Value({this.value}): super._();
  

 final  String? value;

/// Create a copy of StoreEntry
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$StoreEntry_ValueCopyWith<StoreEntry_Value> get copyWith => _$StoreEntry_ValueCopyWithImpl<StoreEntry_Value>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is StoreEntry_Value&&(identical(other.value, value) || other.value == value));
}


@override
int get hashCode => Object.hash(runtimeType,value);

@override
String toString() {
  return 'StoreEntry.value(value: $value)';
}


}

/// @nodoc
abstract mixin class $StoreEntry_ValueCopyWith<$Res> implements $StoreEntryCopyWith<$Res> {
  factory $StoreEntry_ValueCopyWith(StoreEntry_Value value, $Res Function(StoreEntry_Value) _then) = _$StoreEntry_ValueCopyWithImpl;
@useResult
$Res call({
 String? value
});




}
/// @nodoc
class _$StoreEntry_ValueCopyWithImpl<$Res>
    implements $StoreEntry_ValueCopyWith<$Res> {
  _$StoreEntry_ValueCopyWithImpl(this._self, this._then);

  final StoreEntry_Value _self;
  final $Res Function(StoreEntry_Value) _then;

/// Create a copy of StoreEntry
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? value = freezed,}) {
  return _then(StoreEntry_Value(
value: freezed == value ? _self.value : value // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc


class StoreEntry_Failed extends StoreEntry {
  const StoreEntry_Failed({required this.failure}): super._();
  

 final  ShellStoreError failure;

/// Create a copy of StoreEntry
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$StoreEntry_FailedCopyWith<StoreEntry_Failed> get copyWith => _$StoreEntry_FailedCopyWithImpl<StoreEntry_Failed>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is StoreEntry_Failed&&(identical(other.failure, failure) || other.failure == failure));
}


@override
int get hashCode => Object.hash(runtimeType,failure);

@override
String toString() {
  return 'StoreEntry.failed(failure: $failure)';
}


}

/// @nodoc
abstract mixin class $StoreEntry_FailedCopyWith<$Res> implements $StoreEntryCopyWith<$Res> {
  factory $StoreEntry_FailedCopyWith(StoreEntry_Failed value, $Res Function(StoreEntry_Failed) _then) = _$StoreEntry_FailedCopyWithImpl;
@useResult
$Res call({
 ShellStoreError failure
});




}
/// @nodoc
class _$StoreEntry_FailedCopyWithImpl<$Res>
    implements $StoreEntry_FailedCopyWith<$Res> {
  _$StoreEntry_FailedCopyWithImpl(this._self, this._then);

  final StoreEntry_Failed _self;
  final $Res Function(StoreEntry_Failed) _then;

/// Create a copy of StoreEntry
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? failure = null,}) {
  return _then(StoreEntry_Failed(
failure: null == failure ? _self.failure : failure // ignore: cast_nullable_to_non_nullable
as ShellStoreError,
  ));
}


}

/// @nodoc
mixin _$StoreWrite {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is StoreWrite);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'StoreWrite()';
}


}

/// @nodoc
class $StoreWriteCopyWith<$Res>  {
$StoreWriteCopyWith(StoreWrite _, $Res Function(StoreWrite) __);
}


/// Adds pattern-matching-related methods to [StoreWrite].
extension StoreWritePatterns on StoreWrite {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( StoreWrite_Done value)?  done,TResult Function( StoreWrite_Failed value)?  failed,required TResult orElse(),}){
final _that = this;
switch (_that) {
case StoreWrite_Done() when done != null:
return done(_that);case StoreWrite_Failed() when failed != null:
return failed(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( StoreWrite_Done value)  done,required TResult Function( StoreWrite_Failed value)  failed,}){
final _that = this;
switch (_that) {
case StoreWrite_Done():
return done(_that);case StoreWrite_Failed():
return failed(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( StoreWrite_Done value)?  done,TResult? Function( StoreWrite_Failed value)?  failed,}){
final _that = this;
switch (_that) {
case StoreWrite_Done() when done != null:
return done(_that);case StoreWrite_Failed() when failed != null:
return failed(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  done,TResult Function( ShellStoreError failure)?  failed,required TResult orElse(),}) {final _that = this;
switch (_that) {
case StoreWrite_Done() when done != null:
return done();case StoreWrite_Failed() when failed != null:
return failed(_that.failure);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  done,required TResult Function( ShellStoreError failure)  failed,}) {final _that = this;
switch (_that) {
case StoreWrite_Done():
return done();case StoreWrite_Failed():
return failed(_that.failure);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  done,TResult? Function( ShellStoreError failure)?  failed,}) {final _that = this;
switch (_that) {
case StoreWrite_Done() when done != null:
return done();case StoreWrite_Failed() when failed != null:
return failed(_that.failure);case _:
  return null;

}
}

}

/// @nodoc


class StoreWrite_Done extends StoreWrite {
  const StoreWrite_Done(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is StoreWrite_Done);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'StoreWrite.done()';
}


}




/// @nodoc


class StoreWrite_Failed extends StoreWrite {
  const StoreWrite_Failed({required this.failure}): super._();
  

 final  ShellStoreError failure;

/// Create a copy of StoreWrite
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$StoreWrite_FailedCopyWith<StoreWrite_Failed> get copyWith => _$StoreWrite_FailedCopyWithImpl<StoreWrite_Failed>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is StoreWrite_Failed&&(identical(other.failure, failure) || other.failure == failure));
}


@override
int get hashCode => Object.hash(runtimeType,failure);

@override
String toString() {
  return 'StoreWrite.failed(failure: $failure)';
}


}

/// @nodoc
abstract mixin class $StoreWrite_FailedCopyWith<$Res> implements $StoreWriteCopyWith<$Res> {
  factory $StoreWrite_FailedCopyWith(StoreWrite_Failed value, $Res Function(StoreWrite_Failed) _then) = _$StoreWrite_FailedCopyWithImpl;
@useResult
$Res call({
 ShellStoreError failure
});




}
/// @nodoc
class _$StoreWrite_FailedCopyWithImpl<$Res>
    implements $StoreWrite_FailedCopyWith<$Res> {
  _$StoreWrite_FailedCopyWithImpl(this._self, this._then);

  final StoreWrite_Failed _self;
  final $Res Function(StoreWrite_Failed) _then;

/// Create a copy of StoreWrite
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? failure = null,}) {
  return _then(StoreWrite_Failed(
failure: null == failure ? _self.failure : failure // ignore: cast_nullable_to_non_nullable
as ShellStoreError,
  ));
}


}

// dart format on
