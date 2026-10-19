// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'messages.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$CancelledUploads {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is CancelledUploads);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'CancelledUploads()';
}


}

/// @nodoc
class $CancelledUploadsCopyWith<$Res>  {
$CancelledUploadsCopyWith(CancelledUploads _, $Res Function(CancelledUploads) __);
}


/// Adds pattern-matching-related methods to [CancelledUploads].
extension CancelledUploadsPatterns on CancelledUploads {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( CancelledUploads_Listed value)?  listed,TResult Function( CancelledUploads_Every value)?  every,required TResult orElse(),}){
final _that = this;
switch (_that) {
case CancelledUploads_Listed() when listed != null:
return listed(_that);case CancelledUploads_Every() when every != null:
return every(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( CancelledUploads_Listed value)  listed,required TResult Function( CancelledUploads_Every value)  every,}){
final _that = this;
switch (_that) {
case CancelledUploads_Listed():
return listed(_that);case CancelledUploads_Every():
return every(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( CancelledUploads_Listed value)?  listed,TResult? Function( CancelledUploads_Every value)?  every,}){
final _that = this;
switch (_that) {
case CancelledUploads_Listed() when listed != null:
return listed(_that);case CancelledUploads_Every() when every != null:
return every(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( List<String> addresses)?  listed,TResult Function()?  every,required TResult orElse(),}) {final _that = this;
switch (_that) {
case CancelledUploads_Listed() when listed != null:
return listed(_that.addresses);case CancelledUploads_Every() when every != null:
return every();case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( List<String> addresses)  listed,required TResult Function()  every,}) {final _that = this;
switch (_that) {
case CancelledUploads_Listed():
return listed(_that.addresses);case CancelledUploads_Every():
return every();}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( List<String> addresses)?  listed,TResult? Function()?  every,}) {final _that = this;
switch (_that) {
case CancelledUploads_Listed() when listed != null:
return listed(_that.addresses);case CancelledUploads_Every() when every != null:
return every();case _:
  return null;

}
}

}

/// @nodoc


class CancelledUploads_Listed extends CancelledUploads {
  const CancelledUploads_Listed({required final  List<String> addresses}): _addresses = addresses,super._();
  

 final  List<String> _addresses;
 List<String> get addresses {
  if (_addresses is EqualUnmodifiableListView) return _addresses;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_addresses);
}


/// Create a copy of CancelledUploads
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CancelledUploads_ListedCopyWith<CancelledUploads_Listed> get copyWith => _$CancelledUploads_ListedCopyWithImpl<CancelledUploads_Listed>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is CancelledUploads_Listed&&const DeepCollectionEquality().equals(other._addresses, _addresses));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_addresses));

@override
String toString() {
  return 'CancelledUploads.listed(addresses: $addresses)';
}


}

/// @nodoc
abstract mixin class $CancelledUploads_ListedCopyWith<$Res> implements $CancelledUploadsCopyWith<$Res> {
  factory $CancelledUploads_ListedCopyWith(CancelledUploads_Listed value, $Res Function(CancelledUploads_Listed) _then) = _$CancelledUploads_ListedCopyWithImpl;
@useResult
$Res call({
 List<String> addresses
});




}
/// @nodoc
class _$CancelledUploads_ListedCopyWithImpl<$Res>
    implements $CancelledUploads_ListedCopyWith<$Res> {
  _$CancelledUploads_ListedCopyWithImpl(this._self, this._then);

  final CancelledUploads_Listed _self;
  final $Res Function(CancelledUploads_Listed) _then;

/// Create a copy of CancelledUploads
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? addresses = null,}) {
  return _then(CancelledUploads_Listed(
addresses: null == addresses ? _self._addresses : addresses // ignore: cast_nullable_to_non_nullable
as List<String>,
  ));
}


}

/// @nodoc


class CancelledUploads_Every extends CancelledUploads {
  const CancelledUploads_Every(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is CancelledUploads_Every);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'CancelledUploads.every()';
}


}




/// @nodoc
mixin _$Command {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command()';
}


}

/// @nodoc
class $CommandCopyWith<$Res>  {
$CommandCopyWith(Command _, $Res Function(Command) __);
}


/// Adds pattern-matching-related methods to [Command].
extension CommandPatterns on Command {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( Command_Start value)?  start,TResult Function( Command_OpenView value)?  openView,TResult Function( Command_CloseView value)?  closeView,TResult Function( Command_ViewCount value)?  viewCount,TResult Function( Command_ViewWindow value)?  viewWindow,TResult Function( Command_CreateNote value)?  createNote,TResult Function( Command_SetPinned value)?  setPinned,TResult Function( Command_SetArchived value)?  setArchived,TResult Function( Command_SetColour value)?  setColour,TResult Function( Command_AddLabel value)?  addLabel,TResult Function( Command_RemoveLabel value)?  removeLabel,TResult Function( Command_Trash value)?  trash,TResult Function( Command_Restore value)?  restore,TResult Function( Command_DeleteForever value)?  deleteForever,TResult Function( Command_ActOnNotes value)?  actOnNotes,TResult Function( Command_EmptyTrash value)?  emptyTrash,TResult Function( Command_MoveNote value)?  moveNote,TResult Function( Command_SyncPass value)?  syncPass,TResult Function( Command_SyncNow value)?  syncNow,TResult Function( Command_TrashWindow value)?  trashWindow,TResult Function( Command_EmptyDueTrash value)?  emptyDueTrash,TResult Function( Command_OpenNote value)?  openNote,TResult Function( Command_CloseNote value)?  closeNote,TResult Function( Command_Note value)?  note,TResult Function( Command_Edit value)?  edit,TResult Function( Command_Undo value)?  undo,TResult Function( Command_Redo value)?  redo,TResult Function( Command_HoldCaret value)?  holdCaret,TResult Function( Command_ResolveCaret value)?  resolveCaret,TResult Function( Command_MarksOn value)?  marksOn,TResult Function( Command_AttachmentBytes value)?  attachmentBytes,TResult Function( Command_TryPictureAgain value)?  tryPictureAgain,TResult Function( Command_Phase value)?  phase,TResult Function( Command_ServerInfo value)?  serverInfo,TResult Function( Command_AddressVerdict value)?  addressVerdict,TResult Function( Command_CreateAccount value)?  createAccount,TResult Function( Command_Enrol value)?  enrol,TResult Function( Command_RestoreKeysAndEnrol value)?  restoreKeysAndEnrol,TResult Function( Command_Open value)?  open,TResult Function( Command_SignOut value)?  signOut,TResult Function( Command_Passphrase value)?  passphrase,TResult Function( Command_SetPassphrase value)?  setPassphrase,TResult Function( Command_RemovePassphrase value)?  removePassphrase,TResult Function( Command_RestoreKeys value)?  restoreKeys,TResult Function( Command_RecoveryKit value)?  recoveryKit,TResult Function( Command_ApiKeys value)?  apiKeys,TResult Function( Command_MintApiKey value)?  mintApiKey,TResult Function( Command_RevokeApiKey value)?  revokeApiKey,TResult Function( Command_Status value)?  status,TResult Function( Command_Schedule value)?  schedule,TResult Function( Command_Lifecycle value)?  lifecycle,TResult Function( Command_TransferPass value)?  transferPass,TResult Function( Command_UploadsHeld value)?  uploadsHeld,TResult Function( Command_UploadAnswered value)?  uploadAnswered,TResult Function( Command_HeldRows value)?  heldRows,TResult Function( Command_RetryHeld value)?  retryHeld,TResult Function( Command_Notices value)?  notices,TResult Function( Command_AcknowledgeNotice value)?  acknowledgeNotice,TResult Function( Command_KeepCopyContent value)?  keepCopyContent,TResult Function( Command_KeepNote value)?  keepNote,TResult Function( Command_Settings value)?  settings,TResult Function( Command_SetSnapshotCadenceSeconds value)?  setSnapshotCadenceSeconds,TResult Function( Command_MarkRecoveryKitSaved value)?  markRecoveryKitSaved,TResult Function( Command_SetNoteSort value)?  setNoteSort,TResult Function( Command_SetNoteLayout value)?  setNoteLayout,TResult Function( Command_Labels value)?  labels,TResult Function( Command_LabelsCarried value)?  labelsCarried,TResult Function( Command_LabelsMatching value)?  labelsMatching,TResult Function( Command_CreateLabel value)?  createLabel,TResult Function( Command_RenameLabel value)?  renameLabel,TResult Function( Command_TrashLabel value)?  trashLabel,TResult Function( Command_RestoreLabel value)?  restoreLabel,TResult Function( Command_PurgeLabel value)?  purgeLabel,TResult Function( Command_Devices value)?  devices,TResult Function( Command_RenameDevice value)?  renameDevice,TResult Function( Command_RevokeDevice value)?  revokeDevice,required TResult orElse(),}){
final _that = this;
switch (_that) {
case Command_Start() when start != null:
return start(_that);case Command_OpenView() when openView != null:
return openView(_that);case Command_CloseView() when closeView != null:
return closeView(_that);case Command_ViewCount() when viewCount != null:
return viewCount(_that);case Command_ViewWindow() when viewWindow != null:
return viewWindow(_that);case Command_CreateNote() when createNote != null:
return createNote(_that);case Command_SetPinned() when setPinned != null:
return setPinned(_that);case Command_SetArchived() when setArchived != null:
return setArchived(_that);case Command_SetColour() when setColour != null:
return setColour(_that);case Command_AddLabel() when addLabel != null:
return addLabel(_that);case Command_RemoveLabel() when removeLabel != null:
return removeLabel(_that);case Command_Trash() when trash != null:
return trash(_that);case Command_Restore() when restore != null:
return restore(_that);case Command_DeleteForever() when deleteForever != null:
return deleteForever(_that);case Command_ActOnNotes() when actOnNotes != null:
return actOnNotes(_that);case Command_EmptyTrash() when emptyTrash != null:
return emptyTrash(_that);case Command_MoveNote() when moveNote != null:
return moveNote(_that);case Command_SyncPass() when syncPass != null:
return syncPass(_that);case Command_SyncNow() when syncNow != null:
return syncNow(_that);case Command_TrashWindow() when trashWindow != null:
return trashWindow(_that);case Command_EmptyDueTrash() when emptyDueTrash != null:
return emptyDueTrash(_that);case Command_OpenNote() when openNote != null:
return openNote(_that);case Command_CloseNote() when closeNote != null:
return closeNote(_that);case Command_Note() when note != null:
return note(_that);case Command_Edit() when edit != null:
return edit(_that);case Command_Undo() when undo != null:
return undo(_that);case Command_Redo() when redo != null:
return redo(_that);case Command_HoldCaret() when holdCaret != null:
return holdCaret(_that);case Command_ResolveCaret() when resolveCaret != null:
return resolveCaret(_that);case Command_MarksOn() when marksOn != null:
return marksOn(_that);case Command_AttachmentBytes() when attachmentBytes != null:
return attachmentBytes(_that);case Command_TryPictureAgain() when tryPictureAgain != null:
return tryPictureAgain(_that);case Command_Phase() when phase != null:
return phase(_that);case Command_ServerInfo() when serverInfo != null:
return serverInfo(_that);case Command_AddressVerdict() when addressVerdict != null:
return addressVerdict(_that);case Command_CreateAccount() when createAccount != null:
return createAccount(_that);case Command_Enrol() when enrol != null:
return enrol(_that);case Command_RestoreKeysAndEnrol() when restoreKeysAndEnrol != null:
return restoreKeysAndEnrol(_that);case Command_Open() when open != null:
return open(_that);case Command_SignOut() when signOut != null:
return signOut(_that);case Command_Passphrase() when passphrase != null:
return passphrase(_that);case Command_SetPassphrase() when setPassphrase != null:
return setPassphrase(_that);case Command_RemovePassphrase() when removePassphrase != null:
return removePassphrase(_that);case Command_RestoreKeys() when restoreKeys != null:
return restoreKeys(_that);case Command_RecoveryKit() when recoveryKit != null:
return recoveryKit(_that);case Command_ApiKeys() when apiKeys != null:
return apiKeys(_that);case Command_MintApiKey() when mintApiKey != null:
return mintApiKey(_that);case Command_RevokeApiKey() when revokeApiKey != null:
return revokeApiKey(_that);case Command_Status() when status != null:
return status(_that);case Command_Schedule() when schedule != null:
return schedule(_that);case Command_Lifecycle() when lifecycle != null:
return lifecycle(_that);case Command_TransferPass() when transferPass != null:
return transferPass(_that);case Command_UploadsHeld() when uploadsHeld != null:
return uploadsHeld(_that);case Command_UploadAnswered() when uploadAnswered != null:
return uploadAnswered(_that);case Command_HeldRows() when heldRows != null:
return heldRows(_that);case Command_RetryHeld() when retryHeld != null:
return retryHeld(_that);case Command_Notices() when notices != null:
return notices(_that);case Command_AcknowledgeNotice() when acknowledgeNotice != null:
return acknowledgeNotice(_that);case Command_KeepCopyContent() when keepCopyContent != null:
return keepCopyContent(_that);case Command_KeepNote() when keepNote != null:
return keepNote(_that);case Command_Settings() when settings != null:
return settings(_that);case Command_SetSnapshotCadenceSeconds() when setSnapshotCadenceSeconds != null:
return setSnapshotCadenceSeconds(_that);case Command_MarkRecoveryKitSaved() when markRecoveryKitSaved != null:
return markRecoveryKitSaved(_that);case Command_SetNoteSort() when setNoteSort != null:
return setNoteSort(_that);case Command_SetNoteLayout() when setNoteLayout != null:
return setNoteLayout(_that);case Command_Labels() when labels != null:
return labels(_that);case Command_LabelsCarried() when labelsCarried != null:
return labelsCarried(_that);case Command_LabelsMatching() when labelsMatching != null:
return labelsMatching(_that);case Command_CreateLabel() when createLabel != null:
return createLabel(_that);case Command_RenameLabel() when renameLabel != null:
return renameLabel(_that);case Command_TrashLabel() when trashLabel != null:
return trashLabel(_that);case Command_RestoreLabel() when restoreLabel != null:
return restoreLabel(_that);case Command_PurgeLabel() when purgeLabel != null:
return purgeLabel(_that);case Command_Devices() when devices != null:
return devices(_that);case Command_RenameDevice() when renameDevice != null:
return renameDevice(_that);case Command_RevokeDevice() when revokeDevice != null:
return revokeDevice(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( Command_Start value)  start,required TResult Function( Command_OpenView value)  openView,required TResult Function( Command_CloseView value)  closeView,required TResult Function( Command_ViewCount value)  viewCount,required TResult Function( Command_ViewWindow value)  viewWindow,required TResult Function( Command_CreateNote value)  createNote,required TResult Function( Command_SetPinned value)  setPinned,required TResult Function( Command_SetArchived value)  setArchived,required TResult Function( Command_SetColour value)  setColour,required TResult Function( Command_AddLabel value)  addLabel,required TResult Function( Command_RemoveLabel value)  removeLabel,required TResult Function( Command_Trash value)  trash,required TResult Function( Command_Restore value)  restore,required TResult Function( Command_DeleteForever value)  deleteForever,required TResult Function( Command_ActOnNotes value)  actOnNotes,required TResult Function( Command_EmptyTrash value)  emptyTrash,required TResult Function( Command_MoveNote value)  moveNote,required TResult Function( Command_SyncPass value)  syncPass,required TResult Function( Command_SyncNow value)  syncNow,required TResult Function( Command_TrashWindow value)  trashWindow,required TResult Function( Command_EmptyDueTrash value)  emptyDueTrash,required TResult Function( Command_OpenNote value)  openNote,required TResult Function( Command_CloseNote value)  closeNote,required TResult Function( Command_Note value)  note,required TResult Function( Command_Edit value)  edit,required TResult Function( Command_Undo value)  undo,required TResult Function( Command_Redo value)  redo,required TResult Function( Command_HoldCaret value)  holdCaret,required TResult Function( Command_ResolveCaret value)  resolveCaret,required TResult Function( Command_MarksOn value)  marksOn,required TResult Function( Command_AttachmentBytes value)  attachmentBytes,required TResult Function( Command_TryPictureAgain value)  tryPictureAgain,required TResult Function( Command_Phase value)  phase,required TResult Function( Command_ServerInfo value)  serverInfo,required TResult Function( Command_AddressVerdict value)  addressVerdict,required TResult Function( Command_CreateAccount value)  createAccount,required TResult Function( Command_Enrol value)  enrol,required TResult Function( Command_RestoreKeysAndEnrol value)  restoreKeysAndEnrol,required TResult Function( Command_Open value)  open,required TResult Function( Command_SignOut value)  signOut,required TResult Function( Command_Passphrase value)  passphrase,required TResult Function( Command_SetPassphrase value)  setPassphrase,required TResult Function( Command_RemovePassphrase value)  removePassphrase,required TResult Function( Command_RestoreKeys value)  restoreKeys,required TResult Function( Command_RecoveryKit value)  recoveryKit,required TResult Function( Command_ApiKeys value)  apiKeys,required TResult Function( Command_MintApiKey value)  mintApiKey,required TResult Function( Command_RevokeApiKey value)  revokeApiKey,required TResult Function( Command_Status value)  status,required TResult Function( Command_Schedule value)  schedule,required TResult Function( Command_Lifecycle value)  lifecycle,required TResult Function( Command_TransferPass value)  transferPass,required TResult Function( Command_UploadsHeld value)  uploadsHeld,required TResult Function( Command_UploadAnswered value)  uploadAnswered,required TResult Function( Command_HeldRows value)  heldRows,required TResult Function( Command_RetryHeld value)  retryHeld,required TResult Function( Command_Notices value)  notices,required TResult Function( Command_AcknowledgeNotice value)  acknowledgeNotice,required TResult Function( Command_KeepCopyContent value)  keepCopyContent,required TResult Function( Command_KeepNote value)  keepNote,required TResult Function( Command_Settings value)  settings,required TResult Function( Command_SetSnapshotCadenceSeconds value)  setSnapshotCadenceSeconds,required TResult Function( Command_MarkRecoveryKitSaved value)  markRecoveryKitSaved,required TResult Function( Command_SetNoteSort value)  setNoteSort,required TResult Function( Command_SetNoteLayout value)  setNoteLayout,required TResult Function( Command_Labels value)  labels,required TResult Function( Command_LabelsCarried value)  labelsCarried,required TResult Function( Command_LabelsMatching value)  labelsMatching,required TResult Function( Command_CreateLabel value)  createLabel,required TResult Function( Command_RenameLabel value)  renameLabel,required TResult Function( Command_TrashLabel value)  trashLabel,required TResult Function( Command_RestoreLabel value)  restoreLabel,required TResult Function( Command_PurgeLabel value)  purgeLabel,required TResult Function( Command_Devices value)  devices,required TResult Function( Command_RenameDevice value)  renameDevice,required TResult Function( Command_RevokeDevice value)  revokeDevice,}){
final _that = this;
switch (_that) {
case Command_Start():
return start(_that);case Command_OpenView():
return openView(_that);case Command_CloseView():
return closeView(_that);case Command_ViewCount():
return viewCount(_that);case Command_ViewWindow():
return viewWindow(_that);case Command_CreateNote():
return createNote(_that);case Command_SetPinned():
return setPinned(_that);case Command_SetArchived():
return setArchived(_that);case Command_SetColour():
return setColour(_that);case Command_AddLabel():
return addLabel(_that);case Command_RemoveLabel():
return removeLabel(_that);case Command_Trash():
return trash(_that);case Command_Restore():
return restore(_that);case Command_DeleteForever():
return deleteForever(_that);case Command_ActOnNotes():
return actOnNotes(_that);case Command_EmptyTrash():
return emptyTrash(_that);case Command_MoveNote():
return moveNote(_that);case Command_SyncPass():
return syncPass(_that);case Command_SyncNow():
return syncNow(_that);case Command_TrashWindow():
return trashWindow(_that);case Command_EmptyDueTrash():
return emptyDueTrash(_that);case Command_OpenNote():
return openNote(_that);case Command_CloseNote():
return closeNote(_that);case Command_Note():
return note(_that);case Command_Edit():
return edit(_that);case Command_Undo():
return undo(_that);case Command_Redo():
return redo(_that);case Command_HoldCaret():
return holdCaret(_that);case Command_ResolveCaret():
return resolveCaret(_that);case Command_MarksOn():
return marksOn(_that);case Command_AttachmentBytes():
return attachmentBytes(_that);case Command_TryPictureAgain():
return tryPictureAgain(_that);case Command_Phase():
return phase(_that);case Command_ServerInfo():
return serverInfo(_that);case Command_AddressVerdict():
return addressVerdict(_that);case Command_CreateAccount():
return createAccount(_that);case Command_Enrol():
return enrol(_that);case Command_RestoreKeysAndEnrol():
return restoreKeysAndEnrol(_that);case Command_Open():
return open(_that);case Command_SignOut():
return signOut(_that);case Command_Passphrase():
return passphrase(_that);case Command_SetPassphrase():
return setPassphrase(_that);case Command_RemovePassphrase():
return removePassphrase(_that);case Command_RestoreKeys():
return restoreKeys(_that);case Command_RecoveryKit():
return recoveryKit(_that);case Command_ApiKeys():
return apiKeys(_that);case Command_MintApiKey():
return mintApiKey(_that);case Command_RevokeApiKey():
return revokeApiKey(_that);case Command_Status():
return status(_that);case Command_Schedule():
return schedule(_that);case Command_Lifecycle():
return lifecycle(_that);case Command_TransferPass():
return transferPass(_that);case Command_UploadsHeld():
return uploadsHeld(_that);case Command_UploadAnswered():
return uploadAnswered(_that);case Command_HeldRows():
return heldRows(_that);case Command_RetryHeld():
return retryHeld(_that);case Command_Notices():
return notices(_that);case Command_AcknowledgeNotice():
return acknowledgeNotice(_that);case Command_KeepCopyContent():
return keepCopyContent(_that);case Command_KeepNote():
return keepNote(_that);case Command_Settings():
return settings(_that);case Command_SetSnapshotCadenceSeconds():
return setSnapshotCadenceSeconds(_that);case Command_MarkRecoveryKitSaved():
return markRecoveryKitSaved(_that);case Command_SetNoteSort():
return setNoteSort(_that);case Command_SetNoteLayout():
return setNoteLayout(_that);case Command_Labels():
return labels(_that);case Command_LabelsCarried():
return labelsCarried(_that);case Command_LabelsMatching():
return labelsMatching(_that);case Command_CreateLabel():
return createLabel(_that);case Command_RenameLabel():
return renameLabel(_that);case Command_TrashLabel():
return trashLabel(_that);case Command_RestoreLabel():
return restoreLabel(_that);case Command_PurgeLabel():
return purgeLabel(_that);case Command_Devices():
return devices(_that);case Command_RenameDevice():
return renameDevice(_that);case Command_RevokeDevice():
return revokeDevice(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( Command_Start value)?  start,TResult? Function( Command_OpenView value)?  openView,TResult? Function( Command_CloseView value)?  closeView,TResult? Function( Command_ViewCount value)?  viewCount,TResult? Function( Command_ViewWindow value)?  viewWindow,TResult? Function( Command_CreateNote value)?  createNote,TResult? Function( Command_SetPinned value)?  setPinned,TResult? Function( Command_SetArchived value)?  setArchived,TResult? Function( Command_SetColour value)?  setColour,TResult? Function( Command_AddLabel value)?  addLabel,TResult? Function( Command_RemoveLabel value)?  removeLabel,TResult? Function( Command_Trash value)?  trash,TResult? Function( Command_Restore value)?  restore,TResult? Function( Command_DeleteForever value)?  deleteForever,TResult? Function( Command_ActOnNotes value)?  actOnNotes,TResult? Function( Command_EmptyTrash value)?  emptyTrash,TResult? Function( Command_MoveNote value)?  moveNote,TResult? Function( Command_SyncPass value)?  syncPass,TResult? Function( Command_SyncNow value)?  syncNow,TResult? Function( Command_TrashWindow value)?  trashWindow,TResult? Function( Command_EmptyDueTrash value)?  emptyDueTrash,TResult? Function( Command_OpenNote value)?  openNote,TResult? Function( Command_CloseNote value)?  closeNote,TResult? Function( Command_Note value)?  note,TResult? Function( Command_Edit value)?  edit,TResult? Function( Command_Undo value)?  undo,TResult? Function( Command_Redo value)?  redo,TResult? Function( Command_HoldCaret value)?  holdCaret,TResult? Function( Command_ResolveCaret value)?  resolveCaret,TResult? Function( Command_MarksOn value)?  marksOn,TResult? Function( Command_AttachmentBytes value)?  attachmentBytes,TResult? Function( Command_TryPictureAgain value)?  tryPictureAgain,TResult? Function( Command_Phase value)?  phase,TResult? Function( Command_ServerInfo value)?  serverInfo,TResult? Function( Command_AddressVerdict value)?  addressVerdict,TResult? Function( Command_CreateAccount value)?  createAccount,TResult? Function( Command_Enrol value)?  enrol,TResult? Function( Command_RestoreKeysAndEnrol value)?  restoreKeysAndEnrol,TResult? Function( Command_Open value)?  open,TResult? Function( Command_SignOut value)?  signOut,TResult? Function( Command_Passphrase value)?  passphrase,TResult? Function( Command_SetPassphrase value)?  setPassphrase,TResult? Function( Command_RemovePassphrase value)?  removePassphrase,TResult? Function( Command_RestoreKeys value)?  restoreKeys,TResult? Function( Command_RecoveryKit value)?  recoveryKit,TResult? Function( Command_ApiKeys value)?  apiKeys,TResult? Function( Command_MintApiKey value)?  mintApiKey,TResult? Function( Command_RevokeApiKey value)?  revokeApiKey,TResult? Function( Command_Status value)?  status,TResult? Function( Command_Schedule value)?  schedule,TResult? Function( Command_Lifecycle value)?  lifecycle,TResult? Function( Command_TransferPass value)?  transferPass,TResult? Function( Command_UploadsHeld value)?  uploadsHeld,TResult? Function( Command_UploadAnswered value)?  uploadAnswered,TResult? Function( Command_HeldRows value)?  heldRows,TResult? Function( Command_RetryHeld value)?  retryHeld,TResult? Function( Command_Notices value)?  notices,TResult? Function( Command_AcknowledgeNotice value)?  acknowledgeNotice,TResult? Function( Command_KeepCopyContent value)?  keepCopyContent,TResult? Function( Command_KeepNote value)?  keepNote,TResult? Function( Command_Settings value)?  settings,TResult? Function( Command_SetSnapshotCadenceSeconds value)?  setSnapshotCadenceSeconds,TResult? Function( Command_MarkRecoveryKitSaved value)?  markRecoveryKitSaved,TResult? Function( Command_SetNoteSort value)?  setNoteSort,TResult? Function( Command_SetNoteLayout value)?  setNoteLayout,TResult? Function( Command_Labels value)?  labels,TResult? Function( Command_LabelsCarried value)?  labelsCarried,TResult? Function( Command_LabelsMatching value)?  labelsMatching,TResult? Function( Command_CreateLabel value)?  createLabel,TResult? Function( Command_RenameLabel value)?  renameLabel,TResult? Function( Command_TrashLabel value)?  trashLabel,TResult? Function( Command_RestoreLabel value)?  restoreLabel,TResult? Function( Command_PurgeLabel value)?  purgeLabel,TResult? Function( Command_Devices value)?  devices,TResult? Function( Command_RenameDevice value)?  renameDevice,TResult? Function( Command_RevokeDevice value)?  revokeDevice,}){
final _that = this;
switch (_that) {
case Command_Start() when start != null:
return start(_that);case Command_OpenView() when openView != null:
return openView(_that);case Command_CloseView() when closeView != null:
return closeView(_that);case Command_ViewCount() when viewCount != null:
return viewCount(_that);case Command_ViewWindow() when viewWindow != null:
return viewWindow(_that);case Command_CreateNote() when createNote != null:
return createNote(_that);case Command_SetPinned() when setPinned != null:
return setPinned(_that);case Command_SetArchived() when setArchived != null:
return setArchived(_that);case Command_SetColour() when setColour != null:
return setColour(_that);case Command_AddLabel() when addLabel != null:
return addLabel(_that);case Command_RemoveLabel() when removeLabel != null:
return removeLabel(_that);case Command_Trash() when trash != null:
return trash(_that);case Command_Restore() when restore != null:
return restore(_that);case Command_DeleteForever() when deleteForever != null:
return deleteForever(_that);case Command_ActOnNotes() when actOnNotes != null:
return actOnNotes(_that);case Command_EmptyTrash() when emptyTrash != null:
return emptyTrash(_that);case Command_MoveNote() when moveNote != null:
return moveNote(_that);case Command_SyncPass() when syncPass != null:
return syncPass(_that);case Command_SyncNow() when syncNow != null:
return syncNow(_that);case Command_TrashWindow() when trashWindow != null:
return trashWindow(_that);case Command_EmptyDueTrash() when emptyDueTrash != null:
return emptyDueTrash(_that);case Command_OpenNote() when openNote != null:
return openNote(_that);case Command_CloseNote() when closeNote != null:
return closeNote(_that);case Command_Note() when note != null:
return note(_that);case Command_Edit() when edit != null:
return edit(_that);case Command_Undo() when undo != null:
return undo(_that);case Command_Redo() when redo != null:
return redo(_that);case Command_HoldCaret() when holdCaret != null:
return holdCaret(_that);case Command_ResolveCaret() when resolveCaret != null:
return resolveCaret(_that);case Command_MarksOn() when marksOn != null:
return marksOn(_that);case Command_AttachmentBytes() when attachmentBytes != null:
return attachmentBytes(_that);case Command_TryPictureAgain() when tryPictureAgain != null:
return tryPictureAgain(_that);case Command_Phase() when phase != null:
return phase(_that);case Command_ServerInfo() when serverInfo != null:
return serverInfo(_that);case Command_AddressVerdict() when addressVerdict != null:
return addressVerdict(_that);case Command_CreateAccount() when createAccount != null:
return createAccount(_that);case Command_Enrol() when enrol != null:
return enrol(_that);case Command_RestoreKeysAndEnrol() when restoreKeysAndEnrol != null:
return restoreKeysAndEnrol(_that);case Command_Open() when open != null:
return open(_that);case Command_SignOut() when signOut != null:
return signOut(_that);case Command_Passphrase() when passphrase != null:
return passphrase(_that);case Command_SetPassphrase() when setPassphrase != null:
return setPassphrase(_that);case Command_RemovePassphrase() when removePassphrase != null:
return removePassphrase(_that);case Command_RestoreKeys() when restoreKeys != null:
return restoreKeys(_that);case Command_RecoveryKit() when recoveryKit != null:
return recoveryKit(_that);case Command_ApiKeys() when apiKeys != null:
return apiKeys(_that);case Command_MintApiKey() when mintApiKey != null:
return mintApiKey(_that);case Command_RevokeApiKey() when revokeApiKey != null:
return revokeApiKey(_that);case Command_Status() when status != null:
return status(_that);case Command_Schedule() when schedule != null:
return schedule(_that);case Command_Lifecycle() when lifecycle != null:
return lifecycle(_that);case Command_TransferPass() when transferPass != null:
return transferPass(_that);case Command_UploadsHeld() when uploadsHeld != null:
return uploadsHeld(_that);case Command_UploadAnswered() when uploadAnswered != null:
return uploadAnswered(_that);case Command_HeldRows() when heldRows != null:
return heldRows(_that);case Command_RetryHeld() when retryHeld != null:
return retryHeld(_that);case Command_Notices() when notices != null:
return notices(_that);case Command_AcknowledgeNotice() when acknowledgeNotice != null:
return acknowledgeNotice(_that);case Command_KeepCopyContent() when keepCopyContent != null:
return keepCopyContent(_that);case Command_KeepNote() when keepNote != null:
return keepNote(_that);case Command_Settings() when settings != null:
return settings(_that);case Command_SetSnapshotCadenceSeconds() when setSnapshotCadenceSeconds != null:
return setSnapshotCadenceSeconds(_that);case Command_MarkRecoveryKitSaved() when markRecoveryKitSaved != null:
return markRecoveryKitSaved(_that);case Command_SetNoteSort() when setNoteSort != null:
return setNoteSort(_that);case Command_SetNoteLayout() when setNoteLayout != null:
return setNoteLayout(_that);case Command_Labels() when labels != null:
return labels(_that);case Command_LabelsCarried() when labelsCarried != null:
return labelsCarried(_that);case Command_LabelsMatching() when labelsMatching != null:
return labelsMatching(_that);case Command_CreateLabel() when createLabel != null:
return createLabel(_that);case Command_RenameLabel() when renameLabel != null:
return renameLabel(_that);case Command_TrashLabel() when trashLabel != null:
return trashLabel(_that);case Command_RestoreLabel() when restoreLabel != null:
return restoreLabel(_that);case Command_PurgeLabel() when purgeLabel != null:
return purgeLabel(_that);case Command_Devices() when devices != null:
return devices(_that);case Command_RenameDevice() when renameDevice != null:
return renameDevice(_that);case Command_RevokeDevice() when revokeDevice != null:
return revokeDevice(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  start,TResult Function( ViewSort sort,  ViewFilter filter)?  openView,TResult Function( String viewId)?  closeView,TResult Function( String viewId)?  viewCount,TResult Function( String viewId,  int offset,  int count)?  viewWindow,TResult Function()?  createNote,TResult Function( String noteId,  bool pinned)?  setPinned,TResult Function( String noteId,  bool archived)?  setArchived,TResult Function( String noteId,  String? colour)?  setColour,TResult Function( String noteId,  String labelId)?  addLabel,TResult Function( String noteId,  String labelId)?  removeLabel,TResult Function( String noteId)?  trash,TResult Function( String noteId)?  restore,TResult Function( String noteId)?  deleteForever,TResult Function( List<String> noteIds,  NoteAction action)?  actOnNotes,TResult Function()?  emptyTrash,TResult Function( String noteId,  String? previousNoteId,  String? nextNoteId)?  moveNote,TResult Function()?  syncPass,TResult Function()?  syncNow,TResult Function()?  trashWindow,TResult Function()?  emptyDueTrash,TResult Function( String noteId)?  openNote,TResult Function( String noteId)?  closeNote,TResult Function( String noteId)?  note,TResult Function( String noteId,  Operation operation,  int view)?  edit,TResult Function( String noteId)?  undo,TResult Function( String noteId)?  redo,TResult Function( String noteId,  int at,  int view)?  holdCaret,TResult Function( String noteId,  int anchorId)?  resolveCaret,TResult Function( String noteId,  int at,  int end,  int view)?  marksOn,TResult Function( String hash)?  attachmentBytes,TResult Function( String hash)?  tryPictureAgain,TResult Function()?  phase,TResult Function( String baseUrl)?  serverInfo,TResult Function( String typed)?  addressVerdict,TResult Function( String baseUrl,  bool plainHttpConfirmed)?  createAccount,TResult Function( String baseUrl,  SecretString apiKey,  SecretString? secret,  bool plainHttpConfirmed)?  enrol,TResult Function( String baseUrl,  SecretString apiKey,  bool plainHttpConfirmed)?  restoreKeysAndEnrol,TResult Function( String appVersion)?  open,TResult Function()?  signOut,TResult Function()?  passphrase,TResult Function( SecretString? current,  SecretString passphrase)?  setPassphrase,TResult Function( SecretString? current)?  removePassphrase,TResult Function()?  restoreKeys,TResult Function()?  recoveryKit,TResult Function()?  apiKeys,TResult Function()?  mintApiKey,TResult Function( String keyId)?  revokeApiKey,TResult Function()?  status,TResult Function()?  schedule,TResult Function( LifecycleEvent event)?  lifecycle,TResult Function()?  transferPass,TResult Function( List<HeldUpload> held)?  uploadsHeld,TResult Function( String address,  UploadAnswer answer)?  uploadAnswered,TResult Function()?  heldRows,TResult Function( String recordId)?  retryHeld,TResult Function()?  notices,TResult Function( String copyId)?  acknowledgeNotice,TResult Function( String copyId)?  keepCopyContent,TResult Function( String copyId)?  keepNote,TResult Function()?  settings,TResult Function( int seconds)?  setSnapshotCadenceSeconds,TResult Function()?  markRecoveryKitSaved,TResult Function( ViewSort sort)?  setNoteSort,TResult Function( NoteLayout layout)?  setNoteLayout,TResult Function()?  labels,TResult Function( List<String> noteIds)?  labelsCarried,TResult Function( String query)?  labelsMatching,TResult Function( String name)?  createLabel,TResult Function( String labelId,  String name)?  renameLabel,TResult Function( String labelId)?  trashLabel,TResult Function( String labelId)?  restoreLabel,TResult Function( String labelId)?  purgeLabel,TResult Function()?  devices,TResult Function( String deviceId,  String name)?  renameDevice,TResult Function( String deviceRowId)?  revokeDevice,required TResult orElse(),}) {final _that = this;
switch (_that) {
case Command_Start() when start != null:
return start();case Command_OpenView() when openView != null:
return openView(_that.sort,_that.filter);case Command_CloseView() when closeView != null:
return closeView(_that.viewId);case Command_ViewCount() when viewCount != null:
return viewCount(_that.viewId);case Command_ViewWindow() when viewWindow != null:
return viewWindow(_that.viewId,_that.offset,_that.count);case Command_CreateNote() when createNote != null:
return createNote();case Command_SetPinned() when setPinned != null:
return setPinned(_that.noteId,_that.pinned);case Command_SetArchived() when setArchived != null:
return setArchived(_that.noteId,_that.archived);case Command_SetColour() when setColour != null:
return setColour(_that.noteId,_that.colour);case Command_AddLabel() when addLabel != null:
return addLabel(_that.noteId,_that.labelId);case Command_RemoveLabel() when removeLabel != null:
return removeLabel(_that.noteId,_that.labelId);case Command_Trash() when trash != null:
return trash(_that.noteId);case Command_Restore() when restore != null:
return restore(_that.noteId);case Command_DeleteForever() when deleteForever != null:
return deleteForever(_that.noteId);case Command_ActOnNotes() when actOnNotes != null:
return actOnNotes(_that.noteIds,_that.action);case Command_EmptyTrash() when emptyTrash != null:
return emptyTrash();case Command_MoveNote() when moveNote != null:
return moveNote(_that.noteId,_that.previousNoteId,_that.nextNoteId);case Command_SyncPass() when syncPass != null:
return syncPass();case Command_SyncNow() when syncNow != null:
return syncNow();case Command_TrashWindow() when trashWindow != null:
return trashWindow();case Command_EmptyDueTrash() when emptyDueTrash != null:
return emptyDueTrash();case Command_OpenNote() when openNote != null:
return openNote(_that.noteId);case Command_CloseNote() when closeNote != null:
return closeNote(_that.noteId);case Command_Note() when note != null:
return note(_that.noteId);case Command_Edit() when edit != null:
return edit(_that.noteId,_that.operation,_that.view);case Command_Undo() when undo != null:
return undo(_that.noteId);case Command_Redo() when redo != null:
return redo(_that.noteId);case Command_HoldCaret() when holdCaret != null:
return holdCaret(_that.noteId,_that.at,_that.view);case Command_ResolveCaret() when resolveCaret != null:
return resolveCaret(_that.noteId,_that.anchorId);case Command_MarksOn() when marksOn != null:
return marksOn(_that.noteId,_that.at,_that.end,_that.view);case Command_AttachmentBytes() when attachmentBytes != null:
return attachmentBytes(_that.hash);case Command_TryPictureAgain() when tryPictureAgain != null:
return tryPictureAgain(_that.hash);case Command_Phase() when phase != null:
return phase();case Command_ServerInfo() when serverInfo != null:
return serverInfo(_that.baseUrl);case Command_AddressVerdict() when addressVerdict != null:
return addressVerdict(_that.typed);case Command_CreateAccount() when createAccount != null:
return createAccount(_that.baseUrl,_that.plainHttpConfirmed);case Command_Enrol() when enrol != null:
return enrol(_that.baseUrl,_that.apiKey,_that.secret,_that.plainHttpConfirmed);case Command_RestoreKeysAndEnrol() when restoreKeysAndEnrol != null:
return restoreKeysAndEnrol(_that.baseUrl,_that.apiKey,_that.plainHttpConfirmed);case Command_Open() when open != null:
return open(_that.appVersion);case Command_SignOut() when signOut != null:
return signOut();case Command_Passphrase() when passphrase != null:
return passphrase();case Command_SetPassphrase() when setPassphrase != null:
return setPassphrase(_that.current,_that.passphrase);case Command_RemovePassphrase() when removePassphrase != null:
return removePassphrase(_that.current);case Command_RestoreKeys() when restoreKeys != null:
return restoreKeys();case Command_RecoveryKit() when recoveryKit != null:
return recoveryKit();case Command_ApiKeys() when apiKeys != null:
return apiKeys();case Command_MintApiKey() when mintApiKey != null:
return mintApiKey();case Command_RevokeApiKey() when revokeApiKey != null:
return revokeApiKey(_that.keyId);case Command_Status() when status != null:
return status();case Command_Schedule() when schedule != null:
return schedule();case Command_Lifecycle() when lifecycle != null:
return lifecycle(_that.event);case Command_TransferPass() when transferPass != null:
return transferPass();case Command_UploadsHeld() when uploadsHeld != null:
return uploadsHeld(_that.held);case Command_UploadAnswered() when uploadAnswered != null:
return uploadAnswered(_that.address,_that.answer);case Command_HeldRows() when heldRows != null:
return heldRows();case Command_RetryHeld() when retryHeld != null:
return retryHeld(_that.recordId);case Command_Notices() when notices != null:
return notices();case Command_AcknowledgeNotice() when acknowledgeNotice != null:
return acknowledgeNotice(_that.copyId);case Command_KeepCopyContent() when keepCopyContent != null:
return keepCopyContent(_that.copyId);case Command_KeepNote() when keepNote != null:
return keepNote(_that.copyId);case Command_Settings() when settings != null:
return settings();case Command_SetSnapshotCadenceSeconds() when setSnapshotCadenceSeconds != null:
return setSnapshotCadenceSeconds(_that.seconds);case Command_MarkRecoveryKitSaved() when markRecoveryKitSaved != null:
return markRecoveryKitSaved();case Command_SetNoteSort() when setNoteSort != null:
return setNoteSort(_that.sort);case Command_SetNoteLayout() when setNoteLayout != null:
return setNoteLayout(_that.layout);case Command_Labels() when labels != null:
return labels();case Command_LabelsCarried() when labelsCarried != null:
return labelsCarried(_that.noteIds);case Command_LabelsMatching() when labelsMatching != null:
return labelsMatching(_that.query);case Command_CreateLabel() when createLabel != null:
return createLabel(_that.name);case Command_RenameLabel() when renameLabel != null:
return renameLabel(_that.labelId,_that.name);case Command_TrashLabel() when trashLabel != null:
return trashLabel(_that.labelId);case Command_RestoreLabel() when restoreLabel != null:
return restoreLabel(_that.labelId);case Command_PurgeLabel() when purgeLabel != null:
return purgeLabel(_that.labelId);case Command_Devices() when devices != null:
return devices();case Command_RenameDevice() when renameDevice != null:
return renameDevice(_that.deviceId,_that.name);case Command_RevokeDevice() when revokeDevice != null:
return revokeDevice(_that.deviceRowId);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  start,required TResult Function( ViewSort sort,  ViewFilter filter)  openView,required TResult Function( String viewId)  closeView,required TResult Function( String viewId)  viewCount,required TResult Function( String viewId,  int offset,  int count)  viewWindow,required TResult Function()  createNote,required TResult Function( String noteId,  bool pinned)  setPinned,required TResult Function( String noteId,  bool archived)  setArchived,required TResult Function( String noteId,  String? colour)  setColour,required TResult Function( String noteId,  String labelId)  addLabel,required TResult Function( String noteId,  String labelId)  removeLabel,required TResult Function( String noteId)  trash,required TResult Function( String noteId)  restore,required TResult Function( String noteId)  deleteForever,required TResult Function( List<String> noteIds,  NoteAction action)  actOnNotes,required TResult Function()  emptyTrash,required TResult Function( String noteId,  String? previousNoteId,  String? nextNoteId)  moveNote,required TResult Function()  syncPass,required TResult Function()  syncNow,required TResult Function()  trashWindow,required TResult Function()  emptyDueTrash,required TResult Function( String noteId)  openNote,required TResult Function( String noteId)  closeNote,required TResult Function( String noteId)  note,required TResult Function( String noteId,  Operation operation,  int view)  edit,required TResult Function( String noteId)  undo,required TResult Function( String noteId)  redo,required TResult Function( String noteId,  int at,  int view)  holdCaret,required TResult Function( String noteId,  int anchorId)  resolveCaret,required TResult Function( String noteId,  int at,  int end,  int view)  marksOn,required TResult Function( String hash)  attachmentBytes,required TResult Function( String hash)  tryPictureAgain,required TResult Function()  phase,required TResult Function( String baseUrl)  serverInfo,required TResult Function( String typed)  addressVerdict,required TResult Function( String baseUrl,  bool plainHttpConfirmed)  createAccount,required TResult Function( String baseUrl,  SecretString apiKey,  SecretString? secret,  bool plainHttpConfirmed)  enrol,required TResult Function( String baseUrl,  SecretString apiKey,  bool plainHttpConfirmed)  restoreKeysAndEnrol,required TResult Function( String appVersion)  open,required TResult Function()  signOut,required TResult Function()  passphrase,required TResult Function( SecretString? current,  SecretString passphrase)  setPassphrase,required TResult Function( SecretString? current)  removePassphrase,required TResult Function()  restoreKeys,required TResult Function()  recoveryKit,required TResult Function()  apiKeys,required TResult Function()  mintApiKey,required TResult Function( String keyId)  revokeApiKey,required TResult Function()  status,required TResult Function()  schedule,required TResult Function( LifecycleEvent event)  lifecycle,required TResult Function()  transferPass,required TResult Function( List<HeldUpload> held)  uploadsHeld,required TResult Function( String address,  UploadAnswer answer)  uploadAnswered,required TResult Function()  heldRows,required TResult Function( String recordId)  retryHeld,required TResult Function()  notices,required TResult Function( String copyId)  acknowledgeNotice,required TResult Function( String copyId)  keepCopyContent,required TResult Function( String copyId)  keepNote,required TResult Function()  settings,required TResult Function( int seconds)  setSnapshotCadenceSeconds,required TResult Function()  markRecoveryKitSaved,required TResult Function( ViewSort sort)  setNoteSort,required TResult Function( NoteLayout layout)  setNoteLayout,required TResult Function()  labels,required TResult Function( List<String> noteIds)  labelsCarried,required TResult Function( String query)  labelsMatching,required TResult Function( String name)  createLabel,required TResult Function( String labelId,  String name)  renameLabel,required TResult Function( String labelId)  trashLabel,required TResult Function( String labelId)  restoreLabel,required TResult Function( String labelId)  purgeLabel,required TResult Function()  devices,required TResult Function( String deviceId,  String name)  renameDevice,required TResult Function( String deviceRowId)  revokeDevice,}) {final _that = this;
switch (_that) {
case Command_Start():
return start();case Command_OpenView():
return openView(_that.sort,_that.filter);case Command_CloseView():
return closeView(_that.viewId);case Command_ViewCount():
return viewCount(_that.viewId);case Command_ViewWindow():
return viewWindow(_that.viewId,_that.offset,_that.count);case Command_CreateNote():
return createNote();case Command_SetPinned():
return setPinned(_that.noteId,_that.pinned);case Command_SetArchived():
return setArchived(_that.noteId,_that.archived);case Command_SetColour():
return setColour(_that.noteId,_that.colour);case Command_AddLabel():
return addLabel(_that.noteId,_that.labelId);case Command_RemoveLabel():
return removeLabel(_that.noteId,_that.labelId);case Command_Trash():
return trash(_that.noteId);case Command_Restore():
return restore(_that.noteId);case Command_DeleteForever():
return deleteForever(_that.noteId);case Command_ActOnNotes():
return actOnNotes(_that.noteIds,_that.action);case Command_EmptyTrash():
return emptyTrash();case Command_MoveNote():
return moveNote(_that.noteId,_that.previousNoteId,_that.nextNoteId);case Command_SyncPass():
return syncPass();case Command_SyncNow():
return syncNow();case Command_TrashWindow():
return trashWindow();case Command_EmptyDueTrash():
return emptyDueTrash();case Command_OpenNote():
return openNote(_that.noteId);case Command_CloseNote():
return closeNote(_that.noteId);case Command_Note():
return note(_that.noteId);case Command_Edit():
return edit(_that.noteId,_that.operation,_that.view);case Command_Undo():
return undo(_that.noteId);case Command_Redo():
return redo(_that.noteId);case Command_HoldCaret():
return holdCaret(_that.noteId,_that.at,_that.view);case Command_ResolveCaret():
return resolveCaret(_that.noteId,_that.anchorId);case Command_MarksOn():
return marksOn(_that.noteId,_that.at,_that.end,_that.view);case Command_AttachmentBytes():
return attachmentBytes(_that.hash);case Command_TryPictureAgain():
return tryPictureAgain(_that.hash);case Command_Phase():
return phase();case Command_ServerInfo():
return serverInfo(_that.baseUrl);case Command_AddressVerdict():
return addressVerdict(_that.typed);case Command_CreateAccount():
return createAccount(_that.baseUrl,_that.plainHttpConfirmed);case Command_Enrol():
return enrol(_that.baseUrl,_that.apiKey,_that.secret,_that.plainHttpConfirmed);case Command_RestoreKeysAndEnrol():
return restoreKeysAndEnrol(_that.baseUrl,_that.apiKey,_that.plainHttpConfirmed);case Command_Open():
return open(_that.appVersion);case Command_SignOut():
return signOut();case Command_Passphrase():
return passphrase();case Command_SetPassphrase():
return setPassphrase(_that.current,_that.passphrase);case Command_RemovePassphrase():
return removePassphrase(_that.current);case Command_RestoreKeys():
return restoreKeys();case Command_RecoveryKit():
return recoveryKit();case Command_ApiKeys():
return apiKeys();case Command_MintApiKey():
return mintApiKey();case Command_RevokeApiKey():
return revokeApiKey(_that.keyId);case Command_Status():
return status();case Command_Schedule():
return schedule();case Command_Lifecycle():
return lifecycle(_that.event);case Command_TransferPass():
return transferPass();case Command_UploadsHeld():
return uploadsHeld(_that.held);case Command_UploadAnswered():
return uploadAnswered(_that.address,_that.answer);case Command_HeldRows():
return heldRows();case Command_RetryHeld():
return retryHeld(_that.recordId);case Command_Notices():
return notices();case Command_AcknowledgeNotice():
return acknowledgeNotice(_that.copyId);case Command_KeepCopyContent():
return keepCopyContent(_that.copyId);case Command_KeepNote():
return keepNote(_that.copyId);case Command_Settings():
return settings();case Command_SetSnapshotCadenceSeconds():
return setSnapshotCadenceSeconds(_that.seconds);case Command_MarkRecoveryKitSaved():
return markRecoveryKitSaved();case Command_SetNoteSort():
return setNoteSort(_that.sort);case Command_SetNoteLayout():
return setNoteLayout(_that.layout);case Command_Labels():
return labels();case Command_LabelsCarried():
return labelsCarried(_that.noteIds);case Command_LabelsMatching():
return labelsMatching(_that.query);case Command_CreateLabel():
return createLabel(_that.name);case Command_RenameLabel():
return renameLabel(_that.labelId,_that.name);case Command_TrashLabel():
return trashLabel(_that.labelId);case Command_RestoreLabel():
return restoreLabel(_that.labelId);case Command_PurgeLabel():
return purgeLabel(_that.labelId);case Command_Devices():
return devices();case Command_RenameDevice():
return renameDevice(_that.deviceId,_that.name);case Command_RevokeDevice():
return revokeDevice(_that.deviceRowId);}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  start,TResult? Function( ViewSort sort,  ViewFilter filter)?  openView,TResult? Function( String viewId)?  closeView,TResult? Function( String viewId)?  viewCount,TResult? Function( String viewId,  int offset,  int count)?  viewWindow,TResult? Function()?  createNote,TResult? Function( String noteId,  bool pinned)?  setPinned,TResult? Function( String noteId,  bool archived)?  setArchived,TResult? Function( String noteId,  String? colour)?  setColour,TResult? Function( String noteId,  String labelId)?  addLabel,TResult? Function( String noteId,  String labelId)?  removeLabel,TResult? Function( String noteId)?  trash,TResult? Function( String noteId)?  restore,TResult? Function( String noteId)?  deleteForever,TResult? Function( List<String> noteIds,  NoteAction action)?  actOnNotes,TResult? Function()?  emptyTrash,TResult? Function( String noteId,  String? previousNoteId,  String? nextNoteId)?  moveNote,TResult? Function()?  syncPass,TResult? Function()?  syncNow,TResult? Function()?  trashWindow,TResult? Function()?  emptyDueTrash,TResult? Function( String noteId)?  openNote,TResult? Function( String noteId)?  closeNote,TResult? Function( String noteId)?  note,TResult? Function( String noteId,  Operation operation,  int view)?  edit,TResult? Function( String noteId)?  undo,TResult? Function( String noteId)?  redo,TResult? Function( String noteId,  int at,  int view)?  holdCaret,TResult? Function( String noteId,  int anchorId)?  resolveCaret,TResult? Function( String noteId,  int at,  int end,  int view)?  marksOn,TResult? Function( String hash)?  attachmentBytes,TResult? Function( String hash)?  tryPictureAgain,TResult? Function()?  phase,TResult? Function( String baseUrl)?  serverInfo,TResult? Function( String typed)?  addressVerdict,TResult? Function( String baseUrl,  bool plainHttpConfirmed)?  createAccount,TResult? Function( String baseUrl,  SecretString apiKey,  SecretString? secret,  bool plainHttpConfirmed)?  enrol,TResult? Function( String baseUrl,  SecretString apiKey,  bool plainHttpConfirmed)?  restoreKeysAndEnrol,TResult? Function( String appVersion)?  open,TResult? Function()?  signOut,TResult? Function()?  passphrase,TResult? Function( SecretString? current,  SecretString passphrase)?  setPassphrase,TResult? Function( SecretString? current)?  removePassphrase,TResult? Function()?  restoreKeys,TResult? Function()?  recoveryKit,TResult? Function()?  apiKeys,TResult? Function()?  mintApiKey,TResult? Function( String keyId)?  revokeApiKey,TResult? Function()?  status,TResult? Function()?  schedule,TResult? Function( LifecycleEvent event)?  lifecycle,TResult? Function()?  transferPass,TResult? Function( List<HeldUpload> held)?  uploadsHeld,TResult? Function( String address,  UploadAnswer answer)?  uploadAnswered,TResult? Function()?  heldRows,TResult? Function( String recordId)?  retryHeld,TResult? Function()?  notices,TResult? Function( String copyId)?  acknowledgeNotice,TResult? Function( String copyId)?  keepCopyContent,TResult? Function( String copyId)?  keepNote,TResult? Function()?  settings,TResult? Function( int seconds)?  setSnapshotCadenceSeconds,TResult? Function()?  markRecoveryKitSaved,TResult? Function( ViewSort sort)?  setNoteSort,TResult? Function( NoteLayout layout)?  setNoteLayout,TResult? Function()?  labels,TResult? Function( List<String> noteIds)?  labelsCarried,TResult? Function( String query)?  labelsMatching,TResult? Function( String name)?  createLabel,TResult? Function( String labelId,  String name)?  renameLabel,TResult? Function( String labelId)?  trashLabel,TResult? Function( String labelId)?  restoreLabel,TResult? Function( String labelId)?  purgeLabel,TResult? Function()?  devices,TResult? Function( String deviceId,  String name)?  renameDevice,TResult? Function( String deviceRowId)?  revokeDevice,}) {final _that = this;
switch (_that) {
case Command_Start() when start != null:
return start();case Command_OpenView() when openView != null:
return openView(_that.sort,_that.filter);case Command_CloseView() when closeView != null:
return closeView(_that.viewId);case Command_ViewCount() when viewCount != null:
return viewCount(_that.viewId);case Command_ViewWindow() when viewWindow != null:
return viewWindow(_that.viewId,_that.offset,_that.count);case Command_CreateNote() when createNote != null:
return createNote();case Command_SetPinned() when setPinned != null:
return setPinned(_that.noteId,_that.pinned);case Command_SetArchived() when setArchived != null:
return setArchived(_that.noteId,_that.archived);case Command_SetColour() when setColour != null:
return setColour(_that.noteId,_that.colour);case Command_AddLabel() when addLabel != null:
return addLabel(_that.noteId,_that.labelId);case Command_RemoveLabel() when removeLabel != null:
return removeLabel(_that.noteId,_that.labelId);case Command_Trash() when trash != null:
return trash(_that.noteId);case Command_Restore() when restore != null:
return restore(_that.noteId);case Command_DeleteForever() when deleteForever != null:
return deleteForever(_that.noteId);case Command_ActOnNotes() when actOnNotes != null:
return actOnNotes(_that.noteIds,_that.action);case Command_EmptyTrash() when emptyTrash != null:
return emptyTrash();case Command_MoveNote() when moveNote != null:
return moveNote(_that.noteId,_that.previousNoteId,_that.nextNoteId);case Command_SyncPass() when syncPass != null:
return syncPass();case Command_SyncNow() when syncNow != null:
return syncNow();case Command_TrashWindow() when trashWindow != null:
return trashWindow();case Command_EmptyDueTrash() when emptyDueTrash != null:
return emptyDueTrash();case Command_OpenNote() when openNote != null:
return openNote(_that.noteId);case Command_CloseNote() when closeNote != null:
return closeNote(_that.noteId);case Command_Note() when note != null:
return note(_that.noteId);case Command_Edit() when edit != null:
return edit(_that.noteId,_that.operation,_that.view);case Command_Undo() when undo != null:
return undo(_that.noteId);case Command_Redo() when redo != null:
return redo(_that.noteId);case Command_HoldCaret() when holdCaret != null:
return holdCaret(_that.noteId,_that.at,_that.view);case Command_ResolveCaret() when resolveCaret != null:
return resolveCaret(_that.noteId,_that.anchorId);case Command_MarksOn() when marksOn != null:
return marksOn(_that.noteId,_that.at,_that.end,_that.view);case Command_AttachmentBytes() when attachmentBytes != null:
return attachmentBytes(_that.hash);case Command_TryPictureAgain() when tryPictureAgain != null:
return tryPictureAgain(_that.hash);case Command_Phase() when phase != null:
return phase();case Command_ServerInfo() when serverInfo != null:
return serverInfo(_that.baseUrl);case Command_AddressVerdict() when addressVerdict != null:
return addressVerdict(_that.typed);case Command_CreateAccount() when createAccount != null:
return createAccount(_that.baseUrl,_that.plainHttpConfirmed);case Command_Enrol() when enrol != null:
return enrol(_that.baseUrl,_that.apiKey,_that.secret,_that.plainHttpConfirmed);case Command_RestoreKeysAndEnrol() when restoreKeysAndEnrol != null:
return restoreKeysAndEnrol(_that.baseUrl,_that.apiKey,_that.plainHttpConfirmed);case Command_Open() when open != null:
return open(_that.appVersion);case Command_SignOut() when signOut != null:
return signOut();case Command_Passphrase() when passphrase != null:
return passphrase();case Command_SetPassphrase() when setPassphrase != null:
return setPassphrase(_that.current,_that.passphrase);case Command_RemovePassphrase() when removePassphrase != null:
return removePassphrase(_that.current);case Command_RestoreKeys() when restoreKeys != null:
return restoreKeys();case Command_RecoveryKit() when recoveryKit != null:
return recoveryKit();case Command_ApiKeys() when apiKeys != null:
return apiKeys();case Command_MintApiKey() when mintApiKey != null:
return mintApiKey();case Command_RevokeApiKey() when revokeApiKey != null:
return revokeApiKey(_that.keyId);case Command_Status() when status != null:
return status();case Command_Schedule() when schedule != null:
return schedule();case Command_Lifecycle() when lifecycle != null:
return lifecycle(_that.event);case Command_TransferPass() when transferPass != null:
return transferPass();case Command_UploadsHeld() when uploadsHeld != null:
return uploadsHeld(_that.held);case Command_UploadAnswered() when uploadAnswered != null:
return uploadAnswered(_that.address,_that.answer);case Command_HeldRows() when heldRows != null:
return heldRows();case Command_RetryHeld() when retryHeld != null:
return retryHeld(_that.recordId);case Command_Notices() when notices != null:
return notices();case Command_AcknowledgeNotice() when acknowledgeNotice != null:
return acknowledgeNotice(_that.copyId);case Command_KeepCopyContent() when keepCopyContent != null:
return keepCopyContent(_that.copyId);case Command_KeepNote() when keepNote != null:
return keepNote(_that.copyId);case Command_Settings() when settings != null:
return settings();case Command_SetSnapshotCadenceSeconds() when setSnapshotCadenceSeconds != null:
return setSnapshotCadenceSeconds(_that.seconds);case Command_MarkRecoveryKitSaved() when markRecoveryKitSaved != null:
return markRecoveryKitSaved();case Command_SetNoteSort() when setNoteSort != null:
return setNoteSort(_that.sort);case Command_SetNoteLayout() when setNoteLayout != null:
return setNoteLayout(_that.layout);case Command_Labels() when labels != null:
return labels();case Command_LabelsCarried() when labelsCarried != null:
return labelsCarried(_that.noteIds);case Command_LabelsMatching() when labelsMatching != null:
return labelsMatching(_that.query);case Command_CreateLabel() when createLabel != null:
return createLabel(_that.name);case Command_RenameLabel() when renameLabel != null:
return renameLabel(_that.labelId,_that.name);case Command_TrashLabel() when trashLabel != null:
return trashLabel(_that.labelId);case Command_RestoreLabel() when restoreLabel != null:
return restoreLabel(_that.labelId);case Command_PurgeLabel() when purgeLabel != null:
return purgeLabel(_that.labelId);case Command_Devices() when devices != null:
return devices();case Command_RenameDevice() when renameDevice != null:
return renameDevice(_that.deviceId,_that.name);case Command_RevokeDevice() when revokeDevice != null:
return revokeDevice(_that.deviceRowId);case _:
  return null;

}
}

}

/// @nodoc


class Command_Start extends Command {
  const Command_Start(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Start);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.start()';
}


}




/// @nodoc


class Command_OpenView extends Command {
  const Command_OpenView({required this.sort, required this.filter}): super._();
  

 final  ViewSort sort;
 final  ViewFilter filter;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_OpenViewCopyWith<Command_OpenView> get copyWith => _$Command_OpenViewCopyWithImpl<Command_OpenView>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_OpenView&&(identical(other.sort, sort) || other.sort == sort)&&(identical(other.filter, filter) || other.filter == filter));
}


@override
int get hashCode => Object.hash(runtimeType,sort,filter);

@override
String toString() {
  return 'Command.openView(sort: $sort, filter: $filter)';
}


}

/// @nodoc
abstract mixin class $Command_OpenViewCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_OpenViewCopyWith(Command_OpenView value, $Res Function(Command_OpenView) _then) = _$Command_OpenViewCopyWithImpl;
@useResult
$Res call({
 ViewSort sort, ViewFilter filter
});


$ViewSortCopyWith<$Res> get sort;$ViewFilterCopyWith<$Res> get filter;

}
/// @nodoc
class _$Command_OpenViewCopyWithImpl<$Res>
    implements $Command_OpenViewCopyWith<$Res> {
  _$Command_OpenViewCopyWithImpl(this._self, this._then);

  final Command_OpenView _self;
  final $Res Function(Command_OpenView) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? sort = null,Object? filter = null,}) {
  return _then(Command_OpenView(
sort: null == sort ? _self.sort : sort // ignore: cast_nullable_to_non_nullable
as ViewSort,filter: null == filter ? _self.filter : filter // ignore: cast_nullable_to_non_nullable
as ViewFilter,
  ));
}

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$ViewSortCopyWith<$Res> get sort {
  
  return $ViewSortCopyWith<$Res>(_self.sort, (value) {
    return _then(_self.copyWith(sort: value));
  });
}/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$ViewFilterCopyWith<$Res> get filter {
  
  return $ViewFilterCopyWith<$Res>(_self.filter, (value) {
    return _then(_self.copyWith(filter: value));
  });
}
}

/// @nodoc


class Command_CloseView extends Command {
  const Command_CloseView({required this.viewId}): super._();
  

 final  String viewId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_CloseViewCopyWith<Command_CloseView> get copyWith => _$Command_CloseViewCopyWithImpl<Command_CloseView>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_CloseView&&(identical(other.viewId, viewId) || other.viewId == viewId));
}


@override
int get hashCode => Object.hash(runtimeType,viewId);

@override
String toString() {
  return 'Command.closeView(viewId: $viewId)';
}


}

/// @nodoc
abstract mixin class $Command_CloseViewCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_CloseViewCopyWith(Command_CloseView value, $Res Function(Command_CloseView) _then) = _$Command_CloseViewCopyWithImpl;
@useResult
$Res call({
 String viewId
});




}
/// @nodoc
class _$Command_CloseViewCopyWithImpl<$Res>
    implements $Command_CloseViewCopyWith<$Res> {
  _$Command_CloseViewCopyWithImpl(this._self, this._then);

  final Command_CloseView _self;
  final $Res Function(Command_CloseView) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? viewId = null,}) {
  return _then(Command_CloseView(
viewId: null == viewId ? _self.viewId : viewId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_ViewCount extends Command {
  const Command_ViewCount({required this.viewId}): super._();
  

 final  String viewId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_ViewCountCopyWith<Command_ViewCount> get copyWith => _$Command_ViewCountCopyWithImpl<Command_ViewCount>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_ViewCount&&(identical(other.viewId, viewId) || other.viewId == viewId));
}


@override
int get hashCode => Object.hash(runtimeType,viewId);

@override
String toString() {
  return 'Command.viewCount(viewId: $viewId)';
}


}

/// @nodoc
abstract mixin class $Command_ViewCountCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_ViewCountCopyWith(Command_ViewCount value, $Res Function(Command_ViewCount) _then) = _$Command_ViewCountCopyWithImpl;
@useResult
$Res call({
 String viewId
});




}
/// @nodoc
class _$Command_ViewCountCopyWithImpl<$Res>
    implements $Command_ViewCountCopyWith<$Res> {
  _$Command_ViewCountCopyWithImpl(this._self, this._then);

  final Command_ViewCount _self;
  final $Res Function(Command_ViewCount) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? viewId = null,}) {
  return _then(Command_ViewCount(
viewId: null == viewId ? _self.viewId : viewId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_ViewWindow extends Command {
  const Command_ViewWindow({required this.viewId, required this.offset, required this.count}): super._();
  

 final  String viewId;
 final  int offset;
 final  int count;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_ViewWindowCopyWith<Command_ViewWindow> get copyWith => _$Command_ViewWindowCopyWithImpl<Command_ViewWindow>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_ViewWindow&&(identical(other.viewId, viewId) || other.viewId == viewId)&&(identical(other.offset, offset) || other.offset == offset)&&(identical(other.count, count) || other.count == count));
}


@override
int get hashCode => Object.hash(runtimeType,viewId,offset,count);

@override
String toString() {
  return 'Command.viewWindow(viewId: $viewId, offset: $offset, count: $count)';
}


}

/// @nodoc
abstract mixin class $Command_ViewWindowCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_ViewWindowCopyWith(Command_ViewWindow value, $Res Function(Command_ViewWindow) _then) = _$Command_ViewWindowCopyWithImpl;
@useResult
$Res call({
 String viewId, int offset, int count
});




}
/// @nodoc
class _$Command_ViewWindowCopyWithImpl<$Res>
    implements $Command_ViewWindowCopyWith<$Res> {
  _$Command_ViewWindowCopyWithImpl(this._self, this._then);

  final Command_ViewWindow _self;
  final $Res Function(Command_ViewWindow) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? viewId = null,Object? offset = null,Object? count = null,}) {
  return _then(Command_ViewWindow(
viewId: null == viewId ? _self.viewId : viewId // ignore: cast_nullable_to_non_nullable
as String,offset: null == offset ? _self.offset : offset // ignore: cast_nullable_to_non_nullable
as int,count: null == count ? _self.count : count // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Command_CreateNote extends Command {
  const Command_CreateNote(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_CreateNote);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.createNote()';
}


}




/// @nodoc


class Command_SetPinned extends Command {
  const Command_SetPinned({required this.noteId, required this.pinned}): super._();
  

 final  String noteId;
 final  bool pinned;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_SetPinnedCopyWith<Command_SetPinned> get copyWith => _$Command_SetPinnedCopyWithImpl<Command_SetPinned>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_SetPinned&&(identical(other.noteId, noteId) || other.noteId == noteId)&&(identical(other.pinned, pinned) || other.pinned == pinned));
}


@override
int get hashCode => Object.hash(runtimeType,noteId,pinned);

@override
String toString() {
  return 'Command.setPinned(noteId: $noteId, pinned: $pinned)';
}


}

/// @nodoc
abstract mixin class $Command_SetPinnedCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_SetPinnedCopyWith(Command_SetPinned value, $Res Function(Command_SetPinned) _then) = _$Command_SetPinnedCopyWithImpl;
@useResult
$Res call({
 String noteId, bool pinned
});




}
/// @nodoc
class _$Command_SetPinnedCopyWithImpl<$Res>
    implements $Command_SetPinnedCopyWith<$Res> {
  _$Command_SetPinnedCopyWithImpl(this._self, this._then);

  final Command_SetPinned _self;
  final $Res Function(Command_SetPinned) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,Object? pinned = null,}) {
  return _then(Command_SetPinned(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,pinned: null == pinned ? _self.pinned : pinned // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Command_SetArchived extends Command {
  const Command_SetArchived({required this.noteId, required this.archived}): super._();
  

 final  String noteId;
 final  bool archived;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_SetArchivedCopyWith<Command_SetArchived> get copyWith => _$Command_SetArchivedCopyWithImpl<Command_SetArchived>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_SetArchived&&(identical(other.noteId, noteId) || other.noteId == noteId)&&(identical(other.archived, archived) || other.archived == archived));
}


@override
int get hashCode => Object.hash(runtimeType,noteId,archived);

@override
String toString() {
  return 'Command.setArchived(noteId: $noteId, archived: $archived)';
}


}

/// @nodoc
abstract mixin class $Command_SetArchivedCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_SetArchivedCopyWith(Command_SetArchived value, $Res Function(Command_SetArchived) _then) = _$Command_SetArchivedCopyWithImpl;
@useResult
$Res call({
 String noteId, bool archived
});




}
/// @nodoc
class _$Command_SetArchivedCopyWithImpl<$Res>
    implements $Command_SetArchivedCopyWith<$Res> {
  _$Command_SetArchivedCopyWithImpl(this._self, this._then);

  final Command_SetArchived _self;
  final $Res Function(Command_SetArchived) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,Object? archived = null,}) {
  return _then(Command_SetArchived(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,archived: null == archived ? _self.archived : archived // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Command_SetColour extends Command {
  const Command_SetColour({required this.noteId, this.colour}): super._();
  

 final  String noteId;
 final  String? colour;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_SetColourCopyWith<Command_SetColour> get copyWith => _$Command_SetColourCopyWithImpl<Command_SetColour>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_SetColour&&(identical(other.noteId, noteId) || other.noteId == noteId)&&(identical(other.colour, colour) || other.colour == colour));
}


@override
int get hashCode => Object.hash(runtimeType,noteId,colour);

@override
String toString() {
  return 'Command.setColour(noteId: $noteId, colour: $colour)';
}


}

/// @nodoc
abstract mixin class $Command_SetColourCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_SetColourCopyWith(Command_SetColour value, $Res Function(Command_SetColour) _then) = _$Command_SetColourCopyWithImpl;
@useResult
$Res call({
 String noteId, String? colour
});




}
/// @nodoc
class _$Command_SetColourCopyWithImpl<$Res>
    implements $Command_SetColourCopyWith<$Res> {
  _$Command_SetColourCopyWithImpl(this._self, this._then);

  final Command_SetColour _self;
  final $Res Function(Command_SetColour) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,Object? colour = freezed,}) {
  return _then(Command_SetColour(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,colour: freezed == colour ? _self.colour : colour // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc


class Command_AddLabel extends Command {
  const Command_AddLabel({required this.noteId, required this.labelId}): super._();
  

 final  String noteId;
 final  String labelId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_AddLabelCopyWith<Command_AddLabel> get copyWith => _$Command_AddLabelCopyWithImpl<Command_AddLabel>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_AddLabel&&(identical(other.noteId, noteId) || other.noteId == noteId)&&(identical(other.labelId, labelId) || other.labelId == labelId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId,labelId);

@override
String toString() {
  return 'Command.addLabel(noteId: $noteId, labelId: $labelId)';
}


}

/// @nodoc
abstract mixin class $Command_AddLabelCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_AddLabelCopyWith(Command_AddLabel value, $Res Function(Command_AddLabel) _then) = _$Command_AddLabelCopyWithImpl;
@useResult
$Res call({
 String noteId, String labelId
});




}
/// @nodoc
class _$Command_AddLabelCopyWithImpl<$Res>
    implements $Command_AddLabelCopyWith<$Res> {
  _$Command_AddLabelCopyWithImpl(this._self, this._then);

  final Command_AddLabel _self;
  final $Res Function(Command_AddLabel) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,Object? labelId = null,}) {
  return _then(Command_AddLabel(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,labelId: null == labelId ? _self.labelId : labelId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_RemoveLabel extends Command {
  const Command_RemoveLabel({required this.noteId, required this.labelId}): super._();
  

 final  String noteId;
 final  String labelId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_RemoveLabelCopyWith<Command_RemoveLabel> get copyWith => _$Command_RemoveLabelCopyWithImpl<Command_RemoveLabel>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_RemoveLabel&&(identical(other.noteId, noteId) || other.noteId == noteId)&&(identical(other.labelId, labelId) || other.labelId == labelId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId,labelId);

@override
String toString() {
  return 'Command.removeLabel(noteId: $noteId, labelId: $labelId)';
}


}

/// @nodoc
abstract mixin class $Command_RemoveLabelCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_RemoveLabelCopyWith(Command_RemoveLabel value, $Res Function(Command_RemoveLabel) _then) = _$Command_RemoveLabelCopyWithImpl;
@useResult
$Res call({
 String noteId, String labelId
});




}
/// @nodoc
class _$Command_RemoveLabelCopyWithImpl<$Res>
    implements $Command_RemoveLabelCopyWith<$Res> {
  _$Command_RemoveLabelCopyWithImpl(this._self, this._then);

  final Command_RemoveLabel _self;
  final $Res Function(Command_RemoveLabel) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,Object? labelId = null,}) {
  return _then(Command_RemoveLabel(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,labelId: null == labelId ? _self.labelId : labelId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_Trash extends Command {
  const Command_Trash({required this.noteId}): super._();
  

 final  String noteId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_TrashCopyWith<Command_Trash> get copyWith => _$Command_TrashCopyWithImpl<Command_Trash>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Trash&&(identical(other.noteId, noteId) || other.noteId == noteId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId);

@override
String toString() {
  return 'Command.trash(noteId: $noteId)';
}


}

/// @nodoc
abstract mixin class $Command_TrashCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_TrashCopyWith(Command_Trash value, $Res Function(Command_Trash) _then) = _$Command_TrashCopyWithImpl;
@useResult
$Res call({
 String noteId
});




}
/// @nodoc
class _$Command_TrashCopyWithImpl<$Res>
    implements $Command_TrashCopyWith<$Res> {
  _$Command_TrashCopyWithImpl(this._self, this._then);

  final Command_Trash _self;
  final $Res Function(Command_Trash) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,}) {
  return _then(Command_Trash(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_Restore extends Command {
  const Command_Restore({required this.noteId}): super._();
  

 final  String noteId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_RestoreCopyWith<Command_Restore> get copyWith => _$Command_RestoreCopyWithImpl<Command_Restore>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Restore&&(identical(other.noteId, noteId) || other.noteId == noteId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId);

@override
String toString() {
  return 'Command.restore(noteId: $noteId)';
}


}

/// @nodoc
abstract mixin class $Command_RestoreCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_RestoreCopyWith(Command_Restore value, $Res Function(Command_Restore) _then) = _$Command_RestoreCopyWithImpl;
@useResult
$Res call({
 String noteId
});




}
/// @nodoc
class _$Command_RestoreCopyWithImpl<$Res>
    implements $Command_RestoreCopyWith<$Res> {
  _$Command_RestoreCopyWithImpl(this._self, this._then);

  final Command_Restore _self;
  final $Res Function(Command_Restore) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,}) {
  return _then(Command_Restore(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_DeleteForever extends Command {
  const Command_DeleteForever({required this.noteId}): super._();
  

 final  String noteId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_DeleteForeverCopyWith<Command_DeleteForever> get copyWith => _$Command_DeleteForeverCopyWithImpl<Command_DeleteForever>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_DeleteForever&&(identical(other.noteId, noteId) || other.noteId == noteId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId);

@override
String toString() {
  return 'Command.deleteForever(noteId: $noteId)';
}


}

/// @nodoc
abstract mixin class $Command_DeleteForeverCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_DeleteForeverCopyWith(Command_DeleteForever value, $Res Function(Command_DeleteForever) _then) = _$Command_DeleteForeverCopyWithImpl;
@useResult
$Res call({
 String noteId
});




}
/// @nodoc
class _$Command_DeleteForeverCopyWithImpl<$Res>
    implements $Command_DeleteForeverCopyWith<$Res> {
  _$Command_DeleteForeverCopyWithImpl(this._self, this._then);

  final Command_DeleteForever _self;
  final $Res Function(Command_DeleteForever) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,}) {
  return _then(Command_DeleteForever(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_ActOnNotes extends Command {
  const Command_ActOnNotes({required final  List<String> noteIds, required this.action}): _noteIds = noteIds,super._();
  

 final  List<String> _noteIds;
 List<String> get noteIds {
  if (_noteIds is EqualUnmodifiableListView) return _noteIds;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_noteIds);
}

 final  NoteAction action;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_ActOnNotesCopyWith<Command_ActOnNotes> get copyWith => _$Command_ActOnNotesCopyWithImpl<Command_ActOnNotes>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_ActOnNotes&&const DeepCollectionEquality().equals(other._noteIds, _noteIds)&&(identical(other.action, action) || other.action == action));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_noteIds),action);

@override
String toString() {
  return 'Command.actOnNotes(noteIds: $noteIds, action: $action)';
}


}

/// @nodoc
abstract mixin class $Command_ActOnNotesCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_ActOnNotesCopyWith(Command_ActOnNotes value, $Res Function(Command_ActOnNotes) _then) = _$Command_ActOnNotesCopyWithImpl;
@useResult
$Res call({
 List<String> noteIds, NoteAction action
});


$NoteActionCopyWith<$Res> get action;

}
/// @nodoc
class _$Command_ActOnNotesCopyWithImpl<$Res>
    implements $Command_ActOnNotesCopyWith<$Res> {
  _$Command_ActOnNotesCopyWithImpl(this._self, this._then);

  final Command_ActOnNotes _self;
  final $Res Function(Command_ActOnNotes) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteIds = null,Object? action = null,}) {
  return _then(Command_ActOnNotes(
noteIds: null == noteIds ? _self._noteIds : noteIds // ignore: cast_nullable_to_non_nullable
as List<String>,action: null == action ? _self.action : action // ignore: cast_nullable_to_non_nullable
as NoteAction,
  ));
}

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$NoteActionCopyWith<$Res> get action {
  
  return $NoteActionCopyWith<$Res>(_self.action, (value) {
    return _then(_self.copyWith(action: value));
  });
}
}

/// @nodoc


class Command_EmptyTrash extends Command {
  const Command_EmptyTrash(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_EmptyTrash);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.emptyTrash()';
}


}




/// @nodoc


class Command_MoveNote extends Command {
  const Command_MoveNote({required this.noteId, this.previousNoteId, this.nextNoteId}): super._();
  

 final  String noteId;
 final  String? previousNoteId;
 final  String? nextNoteId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_MoveNoteCopyWith<Command_MoveNote> get copyWith => _$Command_MoveNoteCopyWithImpl<Command_MoveNote>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_MoveNote&&(identical(other.noteId, noteId) || other.noteId == noteId)&&(identical(other.previousNoteId, previousNoteId) || other.previousNoteId == previousNoteId)&&(identical(other.nextNoteId, nextNoteId) || other.nextNoteId == nextNoteId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId,previousNoteId,nextNoteId);

@override
String toString() {
  return 'Command.moveNote(noteId: $noteId, previousNoteId: $previousNoteId, nextNoteId: $nextNoteId)';
}


}

/// @nodoc
abstract mixin class $Command_MoveNoteCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_MoveNoteCopyWith(Command_MoveNote value, $Res Function(Command_MoveNote) _then) = _$Command_MoveNoteCopyWithImpl;
@useResult
$Res call({
 String noteId, String? previousNoteId, String? nextNoteId
});




}
/// @nodoc
class _$Command_MoveNoteCopyWithImpl<$Res>
    implements $Command_MoveNoteCopyWith<$Res> {
  _$Command_MoveNoteCopyWithImpl(this._self, this._then);

  final Command_MoveNote _self;
  final $Res Function(Command_MoveNote) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,Object? previousNoteId = freezed,Object? nextNoteId = freezed,}) {
  return _then(Command_MoveNote(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,previousNoteId: freezed == previousNoteId ? _self.previousNoteId : previousNoteId // ignore: cast_nullable_to_non_nullable
as String?,nextNoteId: freezed == nextNoteId ? _self.nextNoteId : nextNoteId // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc


class Command_SyncPass extends Command {
  const Command_SyncPass(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_SyncPass);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.syncPass()';
}


}




/// @nodoc


class Command_SyncNow extends Command {
  const Command_SyncNow(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_SyncNow);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.syncNow()';
}


}




/// @nodoc


class Command_TrashWindow extends Command {
  const Command_TrashWindow(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_TrashWindow);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.trashWindow()';
}


}




/// @nodoc


class Command_EmptyDueTrash extends Command {
  const Command_EmptyDueTrash(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_EmptyDueTrash);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.emptyDueTrash()';
}


}




/// @nodoc


class Command_OpenNote extends Command {
  const Command_OpenNote({required this.noteId}): super._();
  

 final  String noteId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_OpenNoteCopyWith<Command_OpenNote> get copyWith => _$Command_OpenNoteCopyWithImpl<Command_OpenNote>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_OpenNote&&(identical(other.noteId, noteId) || other.noteId == noteId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId);

@override
String toString() {
  return 'Command.openNote(noteId: $noteId)';
}


}

/// @nodoc
abstract mixin class $Command_OpenNoteCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_OpenNoteCopyWith(Command_OpenNote value, $Res Function(Command_OpenNote) _then) = _$Command_OpenNoteCopyWithImpl;
@useResult
$Res call({
 String noteId
});




}
/// @nodoc
class _$Command_OpenNoteCopyWithImpl<$Res>
    implements $Command_OpenNoteCopyWith<$Res> {
  _$Command_OpenNoteCopyWithImpl(this._self, this._then);

  final Command_OpenNote _self;
  final $Res Function(Command_OpenNote) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,}) {
  return _then(Command_OpenNote(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_CloseNote extends Command {
  const Command_CloseNote({required this.noteId}): super._();
  

 final  String noteId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_CloseNoteCopyWith<Command_CloseNote> get copyWith => _$Command_CloseNoteCopyWithImpl<Command_CloseNote>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_CloseNote&&(identical(other.noteId, noteId) || other.noteId == noteId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId);

@override
String toString() {
  return 'Command.closeNote(noteId: $noteId)';
}


}

/// @nodoc
abstract mixin class $Command_CloseNoteCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_CloseNoteCopyWith(Command_CloseNote value, $Res Function(Command_CloseNote) _then) = _$Command_CloseNoteCopyWithImpl;
@useResult
$Res call({
 String noteId
});




}
/// @nodoc
class _$Command_CloseNoteCopyWithImpl<$Res>
    implements $Command_CloseNoteCopyWith<$Res> {
  _$Command_CloseNoteCopyWithImpl(this._self, this._then);

  final Command_CloseNote _self;
  final $Res Function(Command_CloseNote) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,}) {
  return _then(Command_CloseNote(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_Note extends Command {
  const Command_Note({required this.noteId}): super._();
  

 final  String noteId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_NoteCopyWith<Command_Note> get copyWith => _$Command_NoteCopyWithImpl<Command_Note>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Note&&(identical(other.noteId, noteId) || other.noteId == noteId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId);

@override
String toString() {
  return 'Command.note(noteId: $noteId)';
}


}

/// @nodoc
abstract mixin class $Command_NoteCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_NoteCopyWith(Command_Note value, $Res Function(Command_Note) _then) = _$Command_NoteCopyWithImpl;
@useResult
$Res call({
 String noteId
});




}
/// @nodoc
class _$Command_NoteCopyWithImpl<$Res>
    implements $Command_NoteCopyWith<$Res> {
  _$Command_NoteCopyWithImpl(this._self, this._then);

  final Command_Note _self;
  final $Res Function(Command_Note) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,}) {
  return _then(Command_Note(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_Edit extends Command {
  const Command_Edit({required this.noteId, required this.operation, required this.view}): super._();
  

 final  String noteId;
 final  Operation operation;
 final  int view;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_EditCopyWith<Command_Edit> get copyWith => _$Command_EditCopyWithImpl<Command_Edit>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Edit&&(identical(other.noteId, noteId) || other.noteId == noteId)&&(identical(other.operation, operation) || other.operation == operation)&&(identical(other.view, view) || other.view == view));
}


@override
int get hashCode => Object.hash(runtimeType,noteId,operation,view);

@override
String toString() {
  return 'Command.edit(noteId: $noteId, operation: $operation, view: $view)';
}


}

/// @nodoc
abstract mixin class $Command_EditCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_EditCopyWith(Command_Edit value, $Res Function(Command_Edit) _then) = _$Command_EditCopyWithImpl;
@useResult
$Res call({
 String noteId, Operation operation, int view
});


$OperationCopyWith<$Res> get operation;

}
/// @nodoc
class _$Command_EditCopyWithImpl<$Res>
    implements $Command_EditCopyWith<$Res> {
  _$Command_EditCopyWithImpl(this._self, this._then);

  final Command_Edit _self;
  final $Res Function(Command_Edit) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,Object? operation = null,Object? view = null,}) {
  return _then(Command_Edit(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,operation: null == operation ? _self.operation : operation // ignore: cast_nullable_to_non_nullable
as Operation,view: null == view ? _self.view : view // ignore: cast_nullable_to_non_nullable
as int,
  ));
}

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$OperationCopyWith<$Res> get operation {
  
  return $OperationCopyWith<$Res>(_self.operation, (value) {
    return _then(_self.copyWith(operation: value));
  });
}
}

/// @nodoc


class Command_Undo extends Command {
  const Command_Undo({required this.noteId}): super._();
  

 final  String noteId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_UndoCopyWith<Command_Undo> get copyWith => _$Command_UndoCopyWithImpl<Command_Undo>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Undo&&(identical(other.noteId, noteId) || other.noteId == noteId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId);

@override
String toString() {
  return 'Command.undo(noteId: $noteId)';
}


}

/// @nodoc
abstract mixin class $Command_UndoCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_UndoCopyWith(Command_Undo value, $Res Function(Command_Undo) _then) = _$Command_UndoCopyWithImpl;
@useResult
$Res call({
 String noteId
});




}
/// @nodoc
class _$Command_UndoCopyWithImpl<$Res>
    implements $Command_UndoCopyWith<$Res> {
  _$Command_UndoCopyWithImpl(this._self, this._then);

  final Command_Undo _self;
  final $Res Function(Command_Undo) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,}) {
  return _then(Command_Undo(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_Redo extends Command {
  const Command_Redo({required this.noteId}): super._();
  

 final  String noteId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_RedoCopyWith<Command_Redo> get copyWith => _$Command_RedoCopyWithImpl<Command_Redo>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Redo&&(identical(other.noteId, noteId) || other.noteId == noteId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId);

@override
String toString() {
  return 'Command.redo(noteId: $noteId)';
}


}

/// @nodoc
abstract mixin class $Command_RedoCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_RedoCopyWith(Command_Redo value, $Res Function(Command_Redo) _then) = _$Command_RedoCopyWithImpl;
@useResult
$Res call({
 String noteId
});




}
/// @nodoc
class _$Command_RedoCopyWithImpl<$Res>
    implements $Command_RedoCopyWith<$Res> {
  _$Command_RedoCopyWithImpl(this._self, this._then);

  final Command_Redo _self;
  final $Res Function(Command_Redo) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,}) {
  return _then(Command_Redo(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_HoldCaret extends Command {
  const Command_HoldCaret({required this.noteId, required this.at, required this.view}): super._();
  

 final  String noteId;
 final  int at;
/// The view `at` was counted in, as [`Command::Edit`]'s.
 final  int view;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_HoldCaretCopyWith<Command_HoldCaret> get copyWith => _$Command_HoldCaretCopyWithImpl<Command_HoldCaret>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_HoldCaret&&(identical(other.noteId, noteId) || other.noteId == noteId)&&(identical(other.at, at) || other.at == at)&&(identical(other.view, view) || other.view == view));
}


@override
int get hashCode => Object.hash(runtimeType,noteId,at,view);

@override
String toString() {
  return 'Command.holdCaret(noteId: $noteId, at: $at, view: $view)';
}


}

/// @nodoc
abstract mixin class $Command_HoldCaretCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_HoldCaretCopyWith(Command_HoldCaret value, $Res Function(Command_HoldCaret) _then) = _$Command_HoldCaretCopyWithImpl;
@useResult
$Res call({
 String noteId, int at, int view
});




}
/// @nodoc
class _$Command_HoldCaretCopyWithImpl<$Res>
    implements $Command_HoldCaretCopyWith<$Res> {
  _$Command_HoldCaretCopyWithImpl(this._self, this._then);

  final Command_HoldCaret _self;
  final $Res Function(Command_HoldCaret) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,Object? at = null,Object? view = null,}) {
  return _then(Command_HoldCaret(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,at: null == at ? _self.at : at // ignore: cast_nullable_to_non_nullable
as int,view: null == view ? _self.view : view // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Command_ResolveCaret extends Command {
  const Command_ResolveCaret({required this.noteId, required this.anchorId}): super._();
  

 final  String noteId;
 final  int anchorId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_ResolveCaretCopyWith<Command_ResolveCaret> get copyWith => _$Command_ResolveCaretCopyWithImpl<Command_ResolveCaret>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_ResolveCaret&&(identical(other.noteId, noteId) || other.noteId == noteId)&&(identical(other.anchorId, anchorId) || other.anchorId == anchorId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId,anchorId);

@override
String toString() {
  return 'Command.resolveCaret(noteId: $noteId, anchorId: $anchorId)';
}


}

/// @nodoc
abstract mixin class $Command_ResolveCaretCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_ResolveCaretCopyWith(Command_ResolveCaret value, $Res Function(Command_ResolveCaret) _then) = _$Command_ResolveCaretCopyWithImpl;
@useResult
$Res call({
 String noteId, int anchorId
});




}
/// @nodoc
class _$Command_ResolveCaretCopyWithImpl<$Res>
    implements $Command_ResolveCaretCopyWith<$Res> {
  _$Command_ResolveCaretCopyWithImpl(this._self, this._then);

  final Command_ResolveCaret _self;
  final $Res Function(Command_ResolveCaret) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,Object? anchorId = null,}) {
  return _then(Command_ResolveCaret(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,anchorId: null == anchorId ? _self.anchorId : anchorId // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Command_MarksOn extends Command {
  const Command_MarksOn({required this.noteId, required this.at, required this.end, required this.view}): super._();
  

 final  String noteId;
 final  int at;
 final  int end;
/// The view `at` and `end` were counted in, as
/// [`Command::Edit`]'s.
 final  int view;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_MarksOnCopyWith<Command_MarksOn> get copyWith => _$Command_MarksOnCopyWithImpl<Command_MarksOn>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_MarksOn&&(identical(other.noteId, noteId) || other.noteId == noteId)&&(identical(other.at, at) || other.at == at)&&(identical(other.end, end) || other.end == end)&&(identical(other.view, view) || other.view == view));
}


@override
int get hashCode => Object.hash(runtimeType,noteId,at,end,view);

@override
String toString() {
  return 'Command.marksOn(noteId: $noteId, at: $at, end: $end, view: $view)';
}


}

/// @nodoc
abstract mixin class $Command_MarksOnCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_MarksOnCopyWith(Command_MarksOn value, $Res Function(Command_MarksOn) _then) = _$Command_MarksOnCopyWithImpl;
@useResult
$Res call({
 String noteId, int at, int end, int view
});




}
/// @nodoc
class _$Command_MarksOnCopyWithImpl<$Res>
    implements $Command_MarksOnCopyWith<$Res> {
  _$Command_MarksOnCopyWithImpl(this._self, this._then);

  final Command_MarksOn _self;
  final $Res Function(Command_MarksOn) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,Object? at = null,Object? end = null,Object? view = null,}) {
  return _then(Command_MarksOn(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,at: null == at ? _self.at : at // ignore: cast_nullable_to_non_nullable
as int,end: null == end ? _self.end : end // ignore: cast_nullable_to_non_nullable
as int,view: null == view ? _self.view : view // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Command_AttachmentBytes extends Command {
  const Command_AttachmentBytes({required this.hash}): super._();
  

 final  String hash;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_AttachmentBytesCopyWith<Command_AttachmentBytes> get copyWith => _$Command_AttachmentBytesCopyWithImpl<Command_AttachmentBytes>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_AttachmentBytes&&(identical(other.hash, hash) || other.hash == hash));
}


@override
int get hashCode => Object.hash(runtimeType,hash);

@override
String toString() {
  return 'Command.attachmentBytes(hash: $hash)';
}


}

/// @nodoc
abstract mixin class $Command_AttachmentBytesCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_AttachmentBytesCopyWith(Command_AttachmentBytes value, $Res Function(Command_AttachmentBytes) _then) = _$Command_AttachmentBytesCopyWithImpl;
@useResult
$Res call({
 String hash
});




}
/// @nodoc
class _$Command_AttachmentBytesCopyWithImpl<$Res>
    implements $Command_AttachmentBytesCopyWith<$Res> {
  _$Command_AttachmentBytesCopyWithImpl(this._self, this._then);

  final Command_AttachmentBytes _self;
  final $Res Function(Command_AttachmentBytes) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? hash = null,}) {
  return _then(Command_AttachmentBytes(
hash: null == hash ? _self.hash : hash // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_TryPictureAgain extends Command {
  const Command_TryPictureAgain({required this.hash}): super._();
  

 final  String hash;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_TryPictureAgainCopyWith<Command_TryPictureAgain> get copyWith => _$Command_TryPictureAgainCopyWithImpl<Command_TryPictureAgain>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_TryPictureAgain&&(identical(other.hash, hash) || other.hash == hash));
}


@override
int get hashCode => Object.hash(runtimeType,hash);

@override
String toString() {
  return 'Command.tryPictureAgain(hash: $hash)';
}


}

/// @nodoc
abstract mixin class $Command_TryPictureAgainCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_TryPictureAgainCopyWith(Command_TryPictureAgain value, $Res Function(Command_TryPictureAgain) _then) = _$Command_TryPictureAgainCopyWithImpl;
@useResult
$Res call({
 String hash
});




}
/// @nodoc
class _$Command_TryPictureAgainCopyWithImpl<$Res>
    implements $Command_TryPictureAgainCopyWith<$Res> {
  _$Command_TryPictureAgainCopyWithImpl(this._self, this._then);

  final Command_TryPictureAgain _self;
  final $Res Function(Command_TryPictureAgain) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? hash = null,}) {
  return _then(Command_TryPictureAgain(
hash: null == hash ? _self.hash : hash // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_Phase extends Command {
  const Command_Phase(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Phase);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.phase()';
}


}




/// @nodoc


class Command_ServerInfo extends Command {
  const Command_ServerInfo({required this.baseUrl}): super._();
  

 final  String baseUrl;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_ServerInfoCopyWith<Command_ServerInfo> get copyWith => _$Command_ServerInfoCopyWithImpl<Command_ServerInfo>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_ServerInfo&&(identical(other.baseUrl, baseUrl) || other.baseUrl == baseUrl));
}


@override
int get hashCode => Object.hash(runtimeType,baseUrl);

@override
String toString() {
  return 'Command.serverInfo(baseUrl: $baseUrl)';
}


}

/// @nodoc
abstract mixin class $Command_ServerInfoCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_ServerInfoCopyWith(Command_ServerInfo value, $Res Function(Command_ServerInfo) _then) = _$Command_ServerInfoCopyWithImpl;
@useResult
$Res call({
 String baseUrl
});




}
/// @nodoc
class _$Command_ServerInfoCopyWithImpl<$Res>
    implements $Command_ServerInfoCopyWith<$Res> {
  _$Command_ServerInfoCopyWithImpl(this._self, this._then);

  final Command_ServerInfo _self;
  final $Res Function(Command_ServerInfo) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? baseUrl = null,}) {
  return _then(Command_ServerInfo(
baseUrl: null == baseUrl ? _self.baseUrl : baseUrl // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_AddressVerdict extends Command {
  const Command_AddressVerdict({required this.typed}): super._();
  

 final  String typed;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_AddressVerdictCopyWith<Command_AddressVerdict> get copyWith => _$Command_AddressVerdictCopyWithImpl<Command_AddressVerdict>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_AddressVerdict&&(identical(other.typed, typed) || other.typed == typed));
}


@override
int get hashCode => Object.hash(runtimeType,typed);

@override
String toString() {
  return 'Command.addressVerdict(typed: $typed)';
}


}

/// @nodoc
abstract mixin class $Command_AddressVerdictCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_AddressVerdictCopyWith(Command_AddressVerdict value, $Res Function(Command_AddressVerdict) _then) = _$Command_AddressVerdictCopyWithImpl;
@useResult
$Res call({
 String typed
});




}
/// @nodoc
class _$Command_AddressVerdictCopyWithImpl<$Res>
    implements $Command_AddressVerdictCopyWith<$Res> {
  _$Command_AddressVerdictCopyWithImpl(this._self, this._then);

  final Command_AddressVerdict _self;
  final $Res Function(Command_AddressVerdict) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? typed = null,}) {
  return _then(Command_AddressVerdict(
typed: null == typed ? _self.typed : typed // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_CreateAccount extends Command {
  const Command_CreateAccount({required this.baseUrl, required this.plainHttpConfirmed}): super._();
  

 final  String baseUrl;
 final  bool plainHttpConfirmed;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_CreateAccountCopyWith<Command_CreateAccount> get copyWith => _$Command_CreateAccountCopyWithImpl<Command_CreateAccount>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_CreateAccount&&(identical(other.baseUrl, baseUrl) || other.baseUrl == baseUrl)&&(identical(other.plainHttpConfirmed, plainHttpConfirmed) || other.plainHttpConfirmed == plainHttpConfirmed));
}


@override
int get hashCode => Object.hash(runtimeType,baseUrl,plainHttpConfirmed);

@override
String toString() {
  return 'Command.createAccount(baseUrl: $baseUrl, plainHttpConfirmed: $plainHttpConfirmed)';
}


}

/// @nodoc
abstract mixin class $Command_CreateAccountCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_CreateAccountCopyWith(Command_CreateAccount value, $Res Function(Command_CreateAccount) _then) = _$Command_CreateAccountCopyWithImpl;
@useResult
$Res call({
 String baseUrl, bool plainHttpConfirmed
});




}
/// @nodoc
class _$Command_CreateAccountCopyWithImpl<$Res>
    implements $Command_CreateAccountCopyWith<$Res> {
  _$Command_CreateAccountCopyWithImpl(this._self, this._then);

  final Command_CreateAccount _self;
  final $Res Function(Command_CreateAccount) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? baseUrl = null,Object? plainHttpConfirmed = null,}) {
  return _then(Command_CreateAccount(
baseUrl: null == baseUrl ? _self.baseUrl : baseUrl // ignore: cast_nullable_to_non_nullable
as String,plainHttpConfirmed: null == plainHttpConfirmed ? _self.plainHttpConfirmed : plainHttpConfirmed // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Command_Enrol extends Command {
  const Command_Enrol({required this.baseUrl, required this.apiKey, this.secret, required this.plainHttpConfirmed}): super._();
  

 final  String baseUrl;
 final  SecretString apiKey;
 final  SecretString? secret;
 final  bool plainHttpConfirmed;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_EnrolCopyWith<Command_Enrol> get copyWith => _$Command_EnrolCopyWithImpl<Command_Enrol>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Enrol&&(identical(other.baseUrl, baseUrl) || other.baseUrl == baseUrl)&&(identical(other.apiKey, apiKey) || other.apiKey == apiKey)&&(identical(other.secret, secret) || other.secret == secret)&&(identical(other.plainHttpConfirmed, plainHttpConfirmed) || other.plainHttpConfirmed == plainHttpConfirmed));
}


@override
int get hashCode => Object.hash(runtimeType,baseUrl,apiKey,secret,plainHttpConfirmed);

@override
String toString() {
  return 'Command.enrol(baseUrl: $baseUrl, apiKey: $apiKey, secret: $secret, plainHttpConfirmed: $plainHttpConfirmed)';
}


}

/// @nodoc
abstract mixin class $Command_EnrolCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_EnrolCopyWith(Command_Enrol value, $Res Function(Command_Enrol) _then) = _$Command_EnrolCopyWithImpl;
@useResult
$Res call({
 String baseUrl, SecretString apiKey, SecretString? secret, bool plainHttpConfirmed
});




}
/// @nodoc
class _$Command_EnrolCopyWithImpl<$Res>
    implements $Command_EnrolCopyWith<$Res> {
  _$Command_EnrolCopyWithImpl(this._self, this._then);

  final Command_Enrol _self;
  final $Res Function(Command_Enrol) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? baseUrl = null,Object? apiKey = null,Object? secret = freezed,Object? plainHttpConfirmed = null,}) {
  return _then(Command_Enrol(
baseUrl: null == baseUrl ? _self.baseUrl : baseUrl // ignore: cast_nullable_to_non_nullable
as String,apiKey: null == apiKey ? _self.apiKey : apiKey // ignore: cast_nullable_to_non_nullable
as SecretString,secret: freezed == secret ? _self.secret : secret // ignore: cast_nullable_to_non_nullable
as SecretString?,plainHttpConfirmed: null == plainHttpConfirmed ? _self.plainHttpConfirmed : plainHttpConfirmed // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Command_RestoreKeysAndEnrol extends Command {
  const Command_RestoreKeysAndEnrol({required this.baseUrl, required this.apiKey, required this.plainHttpConfirmed}): super._();
  

 final  String baseUrl;
 final  SecretString apiKey;
 final  bool plainHttpConfirmed;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_RestoreKeysAndEnrolCopyWith<Command_RestoreKeysAndEnrol> get copyWith => _$Command_RestoreKeysAndEnrolCopyWithImpl<Command_RestoreKeysAndEnrol>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_RestoreKeysAndEnrol&&(identical(other.baseUrl, baseUrl) || other.baseUrl == baseUrl)&&(identical(other.apiKey, apiKey) || other.apiKey == apiKey)&&(identical(other.plainHttpConfirmed, plainHttpConfirmed) || other.plainHttpConfirmed == plainHttpConfirmed));
}


@override
int get hashCode => Object.hash(runtimeType,baseUrl,apiKey,plainHttpConfirmed);

@override
String toString() {
  return 'Command.restoreKeysAndEnrol(baseUrl: $baseUrl, apiKey: $apiKey, plainHttpConfirmed: $plainHttpConfirmed)';
}


}

/// @nodoc
abstract mixin class $Command_RestoreKeysAndEnrolCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_RestoreKeysAndEnrolCopyWith(Command_RestoreKeysAndEnrol value, $Res Function(Command_RestoreKeysAndEnrol) _then) = _$Command_RestoreKeysAndEnrolCopyWithImpl;
@useResult
$Res call({
 String baseUrl, SecretString apiKey, bool plainHttpConfirmed
});




}
/// @nodoc
class _$Command_RestoreKeysAndEnrolCopyWithImpl<$Res>
    implements $Command_RestoreKeysAndEnrolCopyWith<$Res> {
  _$Command_RestoreKeysAndEnrolCopyWithImpl(this._self, this._then);

  final Command_RestoreKeysAndEnrol _self;
  final $Res Function(Command_RestoreKeysAndEnrol) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? baseUrl = null,Object? apiKey = null,Object? plainHttpConfirmed = null,}) {
  return _then(Command_RestoreKeysAndEnrol(
baseUrl: null == baseUrl ? _self.baseUrl : baseUrl // ignore: cast_nullable_to_non_nullable
as String,apiKey: null == apiKey ? _self.apiKey : apiKey // ignore: cast_nullable_to_non_nullable
as SecretString,plainHttpConfirmed: null == plainHttpConfirmed ? _self.plainHttpConfirmed : plainHttpConfirmed // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Command_Open extends Command {
  const Command_Open({required this.appVersion}): super._();
  

 final  String appVersion;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_OpenCopyWith<Command_Open> get copyWith => _$Command_OpenCopyWithImpl<Command_Open>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Open&&(identical(other.appVersion, appVersion) || other.appVersion == appVersion));
}


@override
int get hashCode => Object.hash(runtimeType,appVersion);

@override
String toString() {
  return 'Command.open(appVersion: $appVersion)';
}


}

/// @nodoc
abstract mixin class $Command_OpenCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_OpenCopyWith(Command_Open value, $Res Function(Command_Open) _then) = _$Command_OpenCopyWithImpl;
@useResult
$Res call({
 String appVersion
});




}
/// @nodoc
class _$Command_OpenCopyWithImpl<$Res>
    implements $Command_OpenCopyWith<$Res> {
  _$Command_OpenCopyWithImpl(this._self, this._then);

  final Command_Open _self;
  final $Res Function(Command_Open) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? appVersion = null,}) {
  return _then(Command_Open(
appVersion: null == appVersion ? _self.appVersion : appVersion // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_SignOut extends Command {
  const Command_SignOut(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_SignOut);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.signOut()';
}


}




/// @nodoc


class Command_Passphrase extends Command {
  const Command_Passphrase(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Passphrase);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.passphrase()';
}


}




/// @nodoc


class Command_SetPassphrase extends Command {
  const Command_SetPassphrase({this.current, required this.passphrase}): super._();
  

 final  SecretString? current;
 final  SecretString passphrase;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_SetPassphraseCopyWith<Command_SetPassphrase> get copyWith => _$Command_SetPassphraseCopyWithImpl<Command_SetPassphrase>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_SetPassphrase&&(identical(other.current, current) || other.current == current)&&(identical(other.passphrase, passphrase) || other.passphrase == passphrase));
}


@override
int get hashCode => Object.hash(runtimeType,current,passphrase);

@override
String toString() {
  return 'Command.setPassphrase(current: $current, passphrase: $passphrase)';
}


}

/// @nodoc
abstract mixin class $Command_SetPassphraseCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_SetPassphraseCopyWith(Command_SetPassphrase value, $Res Function(Command_SetPassphrase) _then) = _$Command_SetPassphraseCopyWithImpl;
@useResult
$Res call({
 SecretString? current, SecretString passphrase
});




}
/// @nodoc
class _$Command_SetPassphraseCopyWithImpl<$Res>
    implements $Command_SetPassphraseCopyWith<$Res> {
  _$Command_SetPassphraseCopyWithImpl(this._self, this._then);

  final Command_SetPassphrase _self;
  final $Res Function(Command_SetPassphrase) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? current = freezed,Object? passphrase = null,}) {
  return _then(Command_SetPassphrase(
current: freezed == current ? _self.current : current // ignore: cast_nullable_to_non_nullable
as SecretString?,passphrase: null == passphrase ? _self.passphrase : passphrase // ignore: cast_nullable_to_non_nullable
as SecretString,
  ));
}


}

/// @nodoc


class Command_RemovePassphrase extends Command {
  const Command_RemovePassphrase({this.current}): super._();
  

 final  SecretString? current;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_RemovePassphraseCopyWith<Command_RemovePassphrase> get copyWith => _$Command_RemovePassphraseCopyWithImpl<Command_RemovePassphrase>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_RemovePassphrase&&(identical(other.current, current) || other.current == current));
}


@override
int get hashCode => Object.hash(runtimeType,current);

@override
String toString() {
  return 'Command.removePassphrase(current: $current)';
}


}

/// @nodoc
abstract mixin class $Command_RemovePassphraseCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_RemovePassphraseCopyWith(Command_RemovePassphrase value, $Res Function(Command_RemovePassphrase) _then) = _$Command_RemovePassphraseCopyWithImpl;
@useResult
$Res call({
 SecretString? current
});




}
/// @nodoc
class _$Command_RemovePassphraseCopyWithImpl<$Res>
    implements $Command_RemovePassphraseCopyWith<$Res> {
  _$Command_RemovePassphraseCopyWithImpl(this._self, this._then);

  final Command_RemovePassphrase _self;
  final $Res Function(Command_RemovePassphrase) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? current = freezed,}) {
  return _then(Command_RemovePassphrase(
current: freezed == current ? _self.current : current // ignore: cast_nullable_to_non_nullable
as SecretString?,
  ));
}


}

/// @nodoc


class Command_RestoreKeys extends Command {
  const Command_RestoreKeys(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_RestoreKeys);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.restoreKeys()';
}


}




/// @nodoc


class Command_RecoveryKit extends Command {
  const Command_RecoveryKit(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_RecoveryKit);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.recoveryKit()';
}


}




/// @nodoc


class Command_ApiKeys extends Command {
  const Command_ApiKeys(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_ApiKeys);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.apiKeys()';
}


}




/// @nodoc


class Command_MintApiKey extends Command {
  const Command_MintApiKey(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_MintApiKey);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.mintApiKey()';
}


}




/// @nodoc


class Command_RevokeApiKey extends Command {
  const Command_RevokeApiKey({required this.keyId}): super._();
  

 final  String keyId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_RevokeApiKeyCopyWith<Command_RevokeApiKey> get copyWith => _$Command_RevokeApiKeyCopyWithImpl<Command_RevokeApiKey>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_RevokeApiKey&&(identical(other.keyId, keyId) || other.keyId == keyId));
}


@override
int get hashCode => Object.hash(runtimeType,keyId);

@override
String toString() {
  return 'Command.revokeApiKey(keyId: $keyId)';
}


}

/// @nodoc
abstract mixin class $Command_RevokeApiKeyCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_RevokeApiKeyCopyWith(Command_RevokeApiKey value, $Res Function(Command_RevokeApiKey) _then) = _$Command_RevokeApiKeyCopyWithImpl;
@useResult
$Res call({
 String keyId
});




}
/// @nodoc
class _$Command_RevokeApiKeyCopyWithImpl<$Res>
    implements $Command_RevokeApiKeyCopyWith<$Res> {
  _$Command_RevokeApiKeyCopyWithImpl(this._self, this._then);

  final Command_RevokeApiKey _self;
  final $Res Function(Command_RevokeApiKey) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? keyId = null,}) {
  return _then(Command_RevokeApiKey(
keyId: null == keyId ? _self.keyId : keyId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_Status extends Command {
  const Command_Status(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Status);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.status()';
}


}




/// @nodoc


class Command_Schedule extends Command {
  const Command_Schedule(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Schedule);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.schedule()';
}


}




/// @nodoc


class Command_Lifecycle extends Command {
  const Command_Lifecycle({required this.event}): super._();
  

 final  LifecycleEvent event;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_LifecycleCopyWith<Command_Lifecycle> get copyWith => _$Command_LifecycleCopyWithImpl<Command_Lifecycle>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Lifecycle&&(identical(other.event, event) || other.event == event));
}


@override
int get hashCode => Object.hash(runtimeType,event);

@override
String toString() {
  return 'Command.lifecycle(event: $event)';
}


}

/// @nodoc
abstract mixin class $Command_LifecycleCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_LifecycleCopyWith(Command_Lifecycle value, $Res Function(Command_Lifecycle) _then) = _$Command_LifecycleCopyWithImpl;
@useResult
$Res call({
 LifecycleEvent event
});




}
/// @nodoc
class _$Command_LifecycleCopyWithImpl<$Res>
    implements $Command_LifecycleCopyWith<$Res> {
  _$Command_LifecycleCopyWithImpl(this._self, this._then);

  final Command_Lifecycle _self;
  final $Res Function(Command_Lifecycle) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? event = null,}) {
  return _then(Command_Lifecycle(
event: null == event ? _self.event : event // ignore: cast_nullable_to_non_nullable
as LifecycleEvent,
  ));
}


}

/// @nodoc


class Command_TransferPass extends Command {
  const Command_TransferPass(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_TransferPass);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.transferPass()';
}


}




/// @nodoc


class Command_UploadsHeld extends Command {
  const Command_UploadsHeld({required final  List<HeldUpload> held}): _held = held,super._();
  

 final  List<HeldUpload> _held;
 List<HeldUpload> get held {
  if (_held is EqualUnmodifiableListView) return _held;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_held);
}


/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_UploadsHeldCopyWith<Command_UploadsHeld> get copyWith => _$Command_UploadsHeldCopyWithImpl<Command_UploadsHeld>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_UploadsHeld&&const DeepCollectionEquality().equals(other._held, _held));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_held));

@override
String toString() {
  return 'Command.uploadsHeld(held: $held)';
}


}

/// @nodoc
abstract mixin class $Command_UploadsHeldCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_UploadsHeldCopyWith(Command_UploadsHeld value, $Res Function(Command_UploadsHeld) _then) = _$Command_UploadsHeldCopyWithImpl;
@useResult
$Res call({
 List<HeldUpload> held
});




}
/// @nodoc
class _$Command_UploadsHeldCopyWithImpl<$Res>
    implements $Command_UploadsHeldCopyWith<$Res> {
  _$Command_UploadsHeldCopyWithImpl(this._self, this._then);

  final Command_UploadsHeld _self;
  final $Res Function(Command_UploadsHeld) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? held = null,}) {
  return _then(Command_UploadsHeld(
held: null == held ? _self._held : held // ignore: cast_nullable_to_non_nullable
as List<HeldUpload>,
  ));
}


}

/// @nodoc


class Command_UploadAnswered extends Command {
  const Command_UploadAnswered({required this.address, required this.answer}): super._();
  

 final  String address;
 final  UploadAnswer answer;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_UploadAnsweredCopyWith<Command_UploadAnswered> get copyWith => _$Command_UploadAnsweredCopyWithImpl<Command_UploadAnswered>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_UploadAnswered&&(identical(other.address, address) || other.address == address)&&(identical(other.answer, answer) || other.answer == answer));
}


@override
int get hashCode => Object.hash(runtimeType,address,answer);

@override
String toString() {
  return 'Command.uploadAnswered(address: $address, answer: $answer)';
}


}

/// @nodoc
abstract mixin class $Command_UploadAnsweredCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_UploadAnsweredCopyWith(Command_UploadAnswered value, $Res Function(Command_UploadAnswered) _then) = _$Command_UploadAnsweredCopyWithImpl;
@useResult
$Res call({
 String address, UploadAnswer answer
});


$UploadAnswerCopyWith<$Res> get answer;

}
/// @nodoc
class _$Command_UploadAnsweredCopyWithImpl<$Res>
    implements $Command_UploadAnsweredCopyWith<$Res> {
  _$Command_UploadAnsweredCopyWithImpl(this._self, this._then);

  final Command_UploadAnswered _self;
  final $Res Function(Command_UploadAnswered) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? address = null,Object? answer = null,}) {
  return _then(Command_UploadAnswered(
address: null == address ? _self.address : address // ignore: cast_nullable_to_non_nullable
as String,answer: null == answer ? _self.answer : answer // ignore: cast_nullable_to_non_nullable
as UploadAnswer,
  ));
}

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$UploadAnswerCopyWith<$Res> get answer {
  
  return $UploadAnswerCopyWith<$Res>(_self.answer, (value) {
    return _then(_self.copyWith(answer: value));
  });
}
}

/// @nodoc


class Command_HeldRows extends Command {
  const Command_HeldRows(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_HeldRows);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.heldRows()';
}


}




/// @nodoc


class Command_RetryHeld extends Command {
  const Command_RetryHeld({required this.recordId}): super._();
  

 final  String recordId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_RetryHeldCopyWith<Command_RetryHeld> get copyWith => _$Command_RetryHeldCopyWithImpl<Command_RetryHeld>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_RetryHeld&&(identical(other.recordId, recordId) || other.recordId == recordId));
}


@override
int get hashCode => Object.hash(runtimeType,recordId);

@override
String toString() {
  return 'Command.retryHeld(recordId: $recordId)';
}


}

/// @nodoc
abstract mixin class $Command_RetryHeldCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_RetryHeldCopyWith(Command_RetryHeld value, $Res Function(Command_RetryHeld) _then) = _$Command_RetryHeldCopyWithImpl;
@useResult
$Res call({
 String recordId
});




}
/// @nodoc
class _$Command_RetryHeldCopyWithImpl<$Res>
    implements $Command_RetryHeldCopyWith<$Res> {
  _$Command_RetryHeldCopyWithImpl(this._self, this._then);

  final Command_RetryHeld _self;
  final $Res Function(Command_RetryHeld) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? recordId = null,}) {
  return _then(Command_RetryHeld(
recordId: null == recordId ? _self.recordId : recordId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_Notices extends Command {
  const Command_Notices(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Notices);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.notices()';
}


}




/// @nodoc


class Command_AcknowledgeNotice extends Command {
  const Command_AcknowledgeNotice({required this.copyId}): super._();
  

 final  String copyId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_AcknowledgeNoticeCopyWith<Command_AcknowledgeNotice> get copyWith => _$Command_AcknowledgeNoticeCopyWithImpl<Command_AcknowledgeNotice>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_AcknowledgeNotice&&(identical(other.copyId, copyId) || other.copyId == copyId));
}


@override
int get hashCode => Object.hash(runtimeType,copyId);

@override
String toString() {
  return 'Command.acknowledgeNotice(copyId: $copyId)';
}


}

/// @nodoc
abstract mixin class $Command_AcknowledgeNoticeCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_AcknowledgeNoticeCopyWith(Command_AcknowledgeNotice value, $Res Function(Command_AcknowledgeNotice) _then) = _$Command_AcknowledgeNoticeCopyWithImpl;
@useResult
$Res call({
 String copyId
});




}
/// @nodoc
class _$Command_AcknowledgeNoticeCopyWithImpl<$Res>
    implements $Command_AcknowledgeNoticeCopyWith<$Res> {
  _$Command_AcknowledgeNoticeCopyWithImpl(this._self, this._then);

  final Command_AcknowledgeNotice _self;
  final $Res Function(Command_AcknowledgeNotice) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? copyId = null,}) {
  return _then(Command_AcknowledgeNotice(
copyId: null == copyId ? _self.copyId : copyId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_KeepCopyContent extends Command {
  const Command_KeepCopyContent({required this.copyId}): super._();
  

 final  String copyId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_KeepCopyContentCopyWith<Command_KeepCopyContent> get copyWith => _$Command_KeepCopyContentCopyWithImpl<Command_KeepCopyContent>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_KeepCopyContent&&(identical(other.copyId, copyId) || other.copyId == copyId));
}


@override
int get hashCode => Object.hash(runtimeType,copyId);

@override
String toString() {
  return 'Command.keepCopyContent(copyId: $copyId)';
}


}

/// @nodoc
abstract mixin class $Command_KeepCopyContentCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_KeepCopyContentCopyWith(Command_KeepCopyContent value, $Res Function(Command_KeepCopyContent) _then) = _$Command_KeepCopyContentCopyWithImpl;
@useResult
$Res call({
 String copyId
});




}
/// @nodoc
class _$Command_KeepCopyContentCopyWithImpl<$Res>
    implements $Command_KeepCopyContentCopyWith<$Res> {
  _$Command_KeepCopyContentCopyWithImpl(this._self, this._then);

  final Command_KeepCopyContent _self;
  final $Res Function(Command_KeepCopyContent) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? copyId = null,}) {
  return _then(Command_KeepCopyContent(
copyId: null == copyId ? _self.copyId : copyId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_KeepNote extends Command {
  const Command_KeepNote({required this.copyId}): super._();
  

 final  String copyId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_KeepNoteCopyWith<Command_KeepNote> get copyWith => _$Command_KeepNoteCopyWithImpl<Command_KeepNote>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_KeepNote&&(identical(other.copyId, copyId) || other.copyId == copyId));
}


@override
int get hashCode => Object.hash(runtimeType,copyId);

@override
String toString() {
  return 'Command.keepNote(copyId: $copyId)';
}


}

/// @nodoc
abstract mixin class $Command_KeepNoteCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_KeepNoteCopyWith(Command_KeepNote value, $Res Function(Command_KeepNote) _then) = _$Command_KeepNoteCopyWithImpl;
@useResult
$Res call({
 String copyId
});




}
/// @nodoc
class _$Command_KeepNoteCopyWithImpl<$Res>
    implements $Command_KeepNoteCopyWith<$Res> {
  _$Command_KeepNoteCopyWithImpl(this._self, this._then);

  final Command_KeepNote _self;
  final $Res Function(Command_KeepNote) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? copyId = null,}) {
  return _then(Command_KeepNote(
copyId: null == copyId ? _self.copyId : copyId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_Settings extends Command {
  const Command_Settings(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Settings);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.settings()';
}


}




/// @nodoc


class Command_SetSnapshotCadenceSeconds extends Command {
  const Command_SetSnapshotCadenceSeconds({required this.seconds}): super._();
  

 final  int seconds;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_SetSnapshotCadenceSecondsCopyWith<Command_SetSnapshotCadenceSeconds> get copyWith => _$Command_SetSnapshotCadenceSecondsCopyWithImpl<Command_SetSnapshotCadenceSeconds>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_SetSnapshotCadenceSeconds&&(identical(other.seconds, seconds) || other.seconds == seconds));
}


@override
int get hashCode => Object.hash(runtimeType,seconds);

@override
String toString() {
  return 'Command.setSnapshotCadenceSeconds(seconds: $seconds)';
}


}

/// @nodoc
abstract mixin class $Command_SetSnapshotCadenceSecondsCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_SetSnapshotCadenceSecondsCopyWith(Command_SetSnapshotCadenceSeconds value, $Res Function(Command_SetSnapshotCadenceSeconds) _then) = _$Command_SetSnapshotCadenceSecondsCopyWithImpl;
@useResult
$Res call({
 int seconds
});




}
/// @nodoc
class _$Command_SetSnapshotCadenceSecondsCopyWithImpl<$Res>
    implements $Command_SetSnapshotCadenceSecondsCopyWith<$Res> {
  _$Command_SetSnapshotCadenceSecondsCopyWithImpl(this._self, this._then);

  final Command_SetSnapshotCadenceSeconds _self;
  final $Res Function(Command_SetSnapshotCadenceSeconds) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? seconds = null,}) {
  return _then(Command_SetSnapshotCadenceSeconds(
seconds: null == seconds ? _self.seconds : seconds // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Command_MarkRecoveryKitSaved extends Command {
  const Command_MarkRecoveryKitSaved(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_MarkRecoveryKitSaved);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.markRecoveryKitSaved()';
}


}




/// @nodoc


class Command_SetNoteSort extends Command {
  const Command_SetNoteSort({required this.sort}): super._();
  

 final  ViewSort sort;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_SetNoteSortCopyWith<Command_SetNoteSort> get copyWith => _$Command_SetNoteSortCopyWithImpl<Command_SetNoteSort>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_SetNoteSort&&(identical(other.sort, sort) || other.sort == sort));
}


@override
int get hashCode => Object.hash(runtimeType,sort);

@override
String toString() {
  return 'Command.setNoteSort(sort: $sort)';
}


}

/// @nodoc
abstract mixin class $Command_SetNoteSortCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_SetNoteSortCopyWith(Command_SetNoteSort value, $Res Function(Command_SetNoteSort) _then) = _$Command_SetNoteSortCopyWithImpl;
@useResult
$Res call({
 ViewSort sort
});


$ViewSortCopyWith<$Res> get sort;

}
/// @nodoc
class _$Command_SetNoteSortCopyWithImpl<$Res>
    implements $Command_SetNoteSortCopyWith<$Res> {
  _$Command_SetNoteSortCopyWithImpl(this._self, this._then);

  final Command_SetNoteSort _self;
  final $Res Function(Command_SetNoteSort) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? sort = null,}) {
  return _then(Command_SetNoteSort(
sort: null == sort ? _self.sort : sort // ignore: cast_nullable_to_non_nullable
as ViewSort,
  ));
}

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$ViewSortCopyWith<$Res> get sort {
  
  return $ViewSortCopyWith<$Res>(_self.sort, (value) {
    return _then(_self.copyWith(sort: value));
  });
}
}

/// @nodoc


class Command_SetNoteLayout extends Command {
  const Command_SetNoteLayout({required this.layout}): super._();
  

 final  NoteLayout layout;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_SetNoteLayoutCopyWith<Command_SetNoteLayout> get copyWith => _$Command_SetNoteLayoutCopyWithImpl<Command_SetNoteLayout>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_SetNoteLayout&&(identical(other.layout, layout) || other.layout == layout));
}


@override
int get hashCode => Object.hash(runtimeType,layout);

@override
String toString() {
  return 'Command.setNoteLayout(layout: $layout)';
}


}

/// @nodoc
abstract mixin class $Command_SetNoteLayoutCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_SetNoteLayoutCopyWith(Command_SetNoteLayout value, $Res Function(Command_SetNoteLayout) _then) = _$Command_SetNoteLayoutCopyWithImpl;
@useResult
$Res call({
 NoteLayout layout
});




}
/// @nodoc
class _$Command_SetNoteLayoutCopyWithImpl<$Res>
    implements $Command_SetNoteLayoutCopyWith<$Res> {
  _$Command_SetNoteLayoutCopyWithImpl(this._self, this._then);

  final Command_SetNoteLayout _self;
  final $Res Function(Command_SetNoteLayout) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? layout = null,}) {
  return _then(Command_SetNoteLayout(
layout: null == layout ? _self.layout : layout // ignore: cast_nullable_to_non_nullable
as NoteLayout,
  ));
}


}

/// @nodoc


class Command_Labels extends Command {
  const Command_Labels(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Labels);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.labels()';
}


}




/// @nodoc


class Command_LabelsCarried extends Command {
  const Command_LabelsCarried({required final  List<String> noteIds}): _noteIds = noteIds,super._();
  

 final  List<String> _noteIds;
 List<String> get noteIds {
  if (_noteIds is EqualUnmodifiableListView) return _noteIds;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_noteIds);
}


/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_LabelsCarriedCopyWith<Command_LabelsCarried> get copyWith => _$Command_LabelsCarriedCopyWithImpl<Command_LabelsCarried>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_LabelsCarried&&const DeepCollectionEquality().equals(other._noteIds, _noteIds));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_noteIds));

@override
String toString() {
  return 'Command.labelsCarried(noteIds: $noteIds)';
}


}

/// @nodoc
abstract mixin class $Command_LabelsCarriedCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_LabelsCarriedCopyWith(Command_LabelsCarried value, $Res Function(Command_LabelsCarried) _then) = _$Command_LabelsCarriedCopyWithImpl;
@useResult
$Res call({
 List<String> noteIds
});




}
/// @nodoc
class _$Command_LabelsCarriedCopyWithImpl<$Res>
    implements $Command_LabelsCarriedCopyWith<$Res> {
  _$Command_LabelsCarriedCopyWithImpl(this._self, this._then);

  final Command_LabelsCarried _self;
  final $Res Function(Command_LabelsCarried) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteIds = null,}) {
  return _then(Command_LabelsCarried(
noteIds: null == noteIds ? _self._noteIds : noteIds // ignore: cast_nullable_to_non_nullable
as List<String>,
  ));
}


}

/// @nodoc


class Command_LabelsMatching extends Command {
  const Command_LabelsMatching({required this.query}): super._();
  

 final  String query;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_LabelsMatchingCopyWith<Command_LabelsMatching> get copyWith => _$Command_LabelsMatchingCopyWithImpl<Command_LabelsMatching>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_LabelsMatching&&(identical(other.query, query) || other.query == query));
}


@override
int get hashCode => Object.hash(runtimeType,query);

@override
String toString() {
  return 'Command.labelsMatching(query: $query)';
}


}

/// @nodoc
abstract mixin class $Command_LabelsMatchingCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_LabelsMatchingCopyWith(Command_LabelsMatching value, $Res Function(Command_LabelsMatching) _then) = _$Command_LabelsMatchingCopyWithImpl;
@useResult
$Res call({
 String query
});




}
/// @nodoc
class _$Command_LabelsMatchingCopyWithImpl<$Res>
    implements $Command_LabelsMatchingCopyWith<$Res> {
  _$Command_LabelsMatchingCopyWithImpl(this._self, this._then);

  final Command_LabelsMatching _self;
  final $Res Function(Command_LabelsMatching) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? query = null,}) {
  return _then(Command_LabelsMatching(
query: null == query ? _self.query : query // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_CreateLabel extends Command {
  const Command_CreateLabel({required this.name}): super._();
  

 final  String name;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_CreateLabelCopyWith<Command_CreateLabel> get copyWith => _$Command_CreateLabelCopyWithImpl<Command_CreateLabel>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_CreateLabel&&(identical(other.name, name) || other.name == name));
}


@override
int get hashCode => Object.hash(runtimeType,name);

@override
String toString() {
  return 'Command.createLabel(name: $name)';
}


}

/// @nodoc
abstract mixin class $Command_CreateLabelCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_CreateLabelCopyWith(Command_CreateLabel value, $Res Function(Command_CreateLabel) _then) = _$Command_CreateLabelCopyWithImpl;
@useResult
$Res call({
 String name
});




}
/// @nodoc
class _$Command_CreateLabelCopyWithImpl<$Res>
    implements $Command_CreateLabelCopyWith<$Res> {
  _$Command_CreateLabelCopyWithImpl(this._self, this._then);

  final Command_CreateLabel _self;
  final $Res Function(Command_CreateLabel) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? name = null,}) {
  return _then(Command_CreateLabel(
name: null == name ? _self.name : name // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_RenameLabel extends Command {
  const Command_RenameLabel({required this.labelId, required this.name}): super._();
  

 final  String labelId;
 final  String name;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_RenameLabelCopyWith<Command_RenameLabel> get copyWith => _$Command_RenameLabelCopyWithImpl<Command_RenameLabel>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_RenameLabel&&(identical(other.labelId, labelId) || other.labelId == labelId)&&(identical(other.name, name) || other.name == name));
}


@override
int get hashCode => Object.hash(runtimeType,labelId,name);

@override
String toString() {
  return 'Command.renameLabel(labelId: $labelId, name: $name)';
}


}

/// @nodoc
abstract mixin class $Command_RenameLabelCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_RenameLabelCopyWith(Command_RenameLabel value, $Res Function(Command_RenameLabel) _then) = _$Command_RenameLabelCopyWithImpl;
@useResult
$Res call({
 String labelId, String name
});




}
/// @nodoc
class _$Command_RenameLabelCopyWithImpl<$Res>
    implements $Command_RenameLabelCopyWith<$Res> {
  _$Command_RenameLabelCopyWithImpl(this._self, this._then);

  final Command_RenameLabel _self;
  final $Res Function(Command_RenameLabel) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? labelId = null,Object? name = null,}) {
  return _then(Command_RenameLabel(
labelId: null == labelId ? _self.labelId : labelId // ignore: cast_nullable_to_non_nullable
as String,name: null == name ? _self.name : name // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_TrashLabel extends Command {
  const Command_TrashLabel({required this.labelId}): super._();
  

 final  String labelId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_TrashLabelCopyWith<Command_TrashLabel> get copyWith => _$Command_TrashLabelCopyWithImpl<Command_TrashLabel>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_TrashLabel&&(identical(other.labelId, labelId) || other.labelId == labelId));
}


@override
int get hashCode => Object.hash(runtimeType,labelId);

@override
String toString() {
  return 'Command.trashLabel(labelId: $labelId)';
}


}

/// @nodoc
abstract mixin class $Command_TrashLabelCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_TrashLabelCopyWith(Command_TrashLabel value, $Res Function(Command_TrashLabel) _then) = _$Command_TrashLabelCopyWithImpl;
@useResult
$Res call({
 String labelId
});




}
/// @nodoc
class _$Command_TrashLabelCopyWithImpl<$Res>
    implements $Command_TrashLabelCopyWith<$Res> {
  _$Command_TrashLabelCopyWithImpl(this._self, this._then);

  final Command_TrashLabel _self;
  final $Res Function(Command_TrashLabel) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? labelId = null,}) {
  return _then(Command_TrashLabel(
labelId: null == labelId ? _self.labelId : labelId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_RestoreLabel extends Command {
  const Command_RestoreLabel({required this.labelId}): super._();
  

 final  String labelId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_RestoreLabelCopyWith<Command_RestoreLabel> get copyWith => _$Command_RestoreLabelCopyWithImpl<Command_RestoreLabel>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_RestoreLabel&&(identical(other.labelId, labelId) || other.labelId == labelId));
}


@override
int get hashCode => Object.hash(runtimeType,labelId);

@override
String toString() {
  return 'Command.restoreLabel(labelId: $labelId)';
}


}

/// @nodoc
abstract mixin class $Command_RestoreLabelCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_RestoreLabelCopyWith(Command_RestoreLabel value, $Res Function(Command_RestoreLabel) _then) = _$Command_RestoreLabelCopyWithImpl;
@useResult
$Res call({
 String labelId
});




}
/// @nodoc
class _$Command_RestoreLabelCopyWithImpl<$Res>
    implements $Command_RestoreLabelCopyWith<$Res> {
  _$Command_RestoreLabelCopyWithImpl(this._self, this._then);

  final Command_RestoreLabel _self;
  final $Res Function(Command_RestoreLabel) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? labelId = null,}) {
  return _then(Command_RestoreLabel(
labelId: null == labelId ? _self.labelId : labelId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_PurgeLabel extends Command {
  const Command_PurgeLabel({required this.labelId}): super._();
  

 final  String labelId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_PurgeLabelCopyWith<Command_PurgeLabel> get copyWith => _$Command_PurgeLabelCopyWithImpl<Command_PurgeLabel>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_PurgeLabel&&(identical(other.labelId, labelId) || other.labelId == labelId));
}


@override
int get hashCode => Object.hash(runtimeType,labelId);

@override
String toString() {
  return 'Command.purgeLabel(labelId: $labelId)';
}


}

/// @nodoc
abstract mixin class $Command_PurgeLabelCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_PurgeLabelCopyWith(Command_PurgeLabel value, $Res Function(Command_PurgeLabel) _then) = _$Command_PurgeLabelCopyWithImpl;
@useResult
$Res call({
 String labelId
});




}
/// @nodoc
class _$Command_PurgeLabelCopyWithImpl<$Res>
    implements $Command_PurgeLabelCopyWith<$Res> {
  _$Command_PurgeLabelCopyWithImpl(this._self, this._then);

  final Command_PurgeLabel _self;
  final $Res Function(Command_PurgeLabel) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? labelId = null,}) {
  return _then(Command_PurgeLabel(
labelId: null == labelId ? _self.labelId : labelId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_Devices extends Command {
  const Command_Devices(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_Devices);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Command.devices()';
}


}




/// @nodoc


class Command_RenameDevice extends Command {
  const Command_RenameDevice({required this.deviceId, required this.name}): super._();
  

 final  String deviceId;
 final  String name;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_RenameDeviceCopyWith<Command_RenameDevice> get copyWith => _$Command_RenameDeviceCopyWithImpl<Command_RenameDevice>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_RenameDevice&&(identical(other.deviceId, deviceId) || other.deviceId == deviceId)&&(identical(other.name, name) || other.name == name));
}


@override
int get hashCode => Object.hash(runtimeType,deviceId,name);

@override
String toString() {
  return 'Command.renameDevice(deviceId: $deviceId, name: $name)';
}


}

/// @nodoc
abstract mixin class $Command_RenameDeviceCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_RenameDeviceCopyWith(Command_RenameDevice value, $Res Function(Command_RenameDevice) _then) = _$Command_RenameDeviceCopyWithImpl;
@useResult
$Res call({
 String deviceId, String name
});




}
/// @nodoc
class _$Command_RenameDeviceCopyWithImpl<$Res>
    implements $Command_RenameDeviceCopyWith<$Res> {
  _$Command_RenameDeviceCopyWithImpl(this._self, this._then);

  final Command_RenameDevice _self;
  final $Res Function(Command_RenameDevice) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? deviceId = null,Object? name = null,}) {
  return _then(Command_RenameDevice(
deviceId: null == deviceId ? _self.deviceId : deviceId // ignore: cast_nullable_to_non_nullable
as String,name: null == name ? _self.name : name // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Command_RevokeDevice extends Command {
  const Command_RevokeDevice({required this.deviceRowId}): super._();
  

 final  String deviceRowId;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Command_RevokeDeviceCopyWith<Command_RevokeDevice> get copyWith => _$Command_RevokeDeviceCopyWithImpl<Command_RevokeDevice>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Command_RevokeDevice&&(identical(other.deviceRowId, deviceRowId) || other.deviceRowId == deviceRowId));
}


@override
int get hashCode => Object.hash(runtimeType,deviceRowId);

@override
String toString() {
  return 'Command.revokeDevice(deviceRowId: $deviceRowId)';
}


}

/// @nodoc
abstract mixin class $Command_RevokeDeviceCopyWith<$Res> implements $CommandCopyWith<$Res> {
  factory $Command_RevokeDeviceCopyWith(Command_RevokeDevice value, $Res Function(Command_RevokeDevice) _then) = _$Command_RevokeDeviceCopyWithImpl;
@useResult
$Res call({
 String deviceRowId
});




}
/// @nodoc
class _$Command_RevokeDeviceCopyWithImpl<$Res>
    implements $Command_RevokeDeviceCopyWith<$Res> {
  _$Command_RevokeDeviceCopyWithImpl(this._self, this._then);

  final Command_RevokeDevice _self;
  final $Res Function(Command_RevokeDevice) _then;

/// Create a copy of Command
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? deviceRowId = null,}) {
  return _then(Command_RevokeDevice(
deviceRowId: null == deviceRowId ? _self.deviceRowId : deviceRowId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc
mixin _$CoreEvent {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'CoreEvent()';
}


}

/// @nodoc
class $CoreEventCopyWith<$Res>  {
$CoreEventCopyWith(CoreEvent _, $Res Function(CoreEvent) __);
}


/// Adds pattern-matching-related methods to [CoreEvent].
extension CoreEventPatterns on CoreEvent {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( CoreEvent_ViewChanged value)?  viewChanged,TResult Function( CoreEvent_NoteChanged value)?  noteChanged,TResult Function( CoreEvent_StatusChanged value)?  statusChanged,TResult Function( CoreEvent_PhaseChanged value)?  phaseChanged,TResult Function( CoreEvent_NoticeRaised value)?  noticeRaised,TResult Function( CoreEvent_DeletedNotesReturned value)?  deletedNotesReturned,TResult Function( CoreEvent_AttachmentsArrived value)?  attachmentsArrived,TResult Function( CoreEvent_UploadsOrdered value)?  uploadsOrdered,TResult Function( CoreEvent_UploadsCancelled value)?  uploadsCancelled,TResult Function( CoreEvent_PassFinished value)?  passFinished,TResult Function( CoreEvent_LabelsChanged value)?  labelsChanged,TResult Function( CoreEvent_Logged value)?  logged,required TResult orElse(),}){
final _that = this;
switch (_that) {
case CoreEvent_ViewChanged() when viewChanged != null:
return viewChanged(_that);case CoreEvent_NoteChanged() when noteChanged != null:
return noteChanged(_that);case CoreEvent_StatusChanged() when statusChanged != null:
return statusChanged(_that);case CoreEvent_PhaseChanged() when phaseChanged != null:
return phaseChanged(_that);case CoreEvent_NoticeRaised() when noticeRaised != null:
return noticeRaised(_that);case CoreEvent_DeletedNotesReturned() when deletedNotesReturned != null:
return deletedNotesReturned(_that);case CoreEvent_AttachmentsArrived() when attachmentsArrived != null:
return attachmentsArrived(_that);case CoreEvent_UploadsOrdered() when uploadsOrdered != null:
return uploadsOrdered(_that);case CoreEvent_UploadsCancelled() when uploadsCancelled != null:
return uploadsCancelled(_that);case CoreEvent_PassFinished() when passFinished != null:
return passFinished(_that);case CoreEvent_LabelsChanged() when labelsChanged != null:
return labelsChanged(_that);case CoreEvent_Logged() when logged != null:
return logged(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( CoreEvent_ViewChanged value)  viewChanged,required TResult Function( CoreEvent_NoteChanged value)  noteChanged,required TResult Function( CoreEvent_StatusChanged value)  statusChanged,required TResult Function( CoreEvent_PhaseChanged value)  phaseChanged,required TResult Function( CoreEvent_NoticeRaised value)  noticeRaised,required TResult Function( CoreEvent_DeletedNotesReturned value)  deletedNotesReturned,required TResult Function( CoreEvent_AttachmentsArrived value)  attachmentsArrived,required TResult Function( CoreEvent_UploadsOrdered value)  uploadsOrdered,required TResult Function( CoreEvent_UploadsCancelled value)  uploadsCancelled,required TResult Function( CoreEvent_PassFinished value)  passFinished,required TResult Function( CoreEvent_LabelsChanged value)  labelsChanged,required TResult Function( CoreEvent_Logged value)  logged,}){
final _that = this;
switch (_that) {
case CoreEvent_ViewChanged():
return viewChanged(_that);case CoreEvent_NoteChanged():
return noteChanged(_that);case CoreEvent_StatusChanged():
return statusChanged(_that);case CoreEvent_PhaseChanged():
return phaseChanged(_that);case CoreEvent_NoticeRaised():
return noticeRaised(_that);case CoreEvent_DeletedNotesReturned():
return deletedNotesReturned(_that);case CoreEvent_AttachmentsArrived():
return attachmentsArrived(_that);case CoreEvent_UploadsOrdered():
return uploadsOrdered(_that);case CoreEvent_UploadsCancelled():
return uploadsCancelled(_that);case CoreEvent_PassFinished():
return passFinished(_that);case CoreEvent_LabelsChanged():
return labelsChanged(_that);case CoreEvent_Logged():
return logged(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( CoreEvent_ViewChanged value)?  viewChanged,TResult? Function( CoreEvent_NoteChanged value)?  noteChanged,TResult? Function( CoreEvent_StatusChanged value)?  statusChanged,TResult? Function( CoreEvent_PhaseChanged value)?  phaseChanged,TResult? Function( CoreEvent_NoticeRaised value)?  noticeRaised,TResult? Function( CoreEvent_DeletedNotesReturned value)?  deletedNotesReturned,TResult? Function( CoreEvent_AttachmentsArrived value)?  attachmentsArrived,TResult? Function( CoreEvent_UploadsOrdered value)?  uploadsOrdered,TResult? Function( CoreEvent_UploadsCancelled value)?  uploadsCancelled,TResult? Function( CoreEvent_PassFinished value)?  passFinished,TResult? Function( CoreEvent_LabelsChanged value)?  labelsChanged,TResult? Function( CoreEvent_Logged value)?  logged,}){
final _that = this;
switch (_that) {
case CoreEvent_ViewChanged() when viewChanged != null:
return viewChanged(_that);case CoreEvent_NoteChanged() when noteChanged != null:
return noteChanged(_that);case CoreEvent_StatusChanged() when statusChanged != null:
return statusChanged(_that);case CoreEvent_PhaseChanged() when phaseChanged != null:
return phaseChanged(_that);case CoreEvent_NoticeRaised() when noticeRaised != null:
return noticeRaised(_that);case CoreEvent_DeletedNotesReturned() when deletedNotesReturned != null:
return deletedNotesReturned(_that);case CoreEvent_AttachmentsArrived() when attachmentsArrived != null:
return attachmentsArrived(_that);case CoreEvent_UploadsOrdered() when uploadsOrdered != null:
return uploadsOrdered(_that);case CoreEvent_UploadsCancelled() when uploadsCancelled != null:
return uploadsCancelled(_that);case CoreEvent_PassFinished() when passFinished != null:
return passFinished(_that);case CoreEvent_LabelsChanged() when labelsChanged != null:
return labelsChanged(_that);case CoreEvent_Logged() when logged != null:
return logged(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( String viewId,  int from,  int to,  Origin origin)?  viewChanged,TResult Function( String noteId,  Origin origin)?  noteChanged,TResult Function()?  statusChanged,TResult Function( Phase phase)?  phaseChanged,TResult Function( Notice notice)?  noticeRaised,TResult Function( List<String> noteIds)?  deletedNotesReturned,TResult Function( List<String> hashes)?  attachmentsArrived,TResult Function( List<UploadOrder> orders)?  uploadsOrdered,TResult Function( CancelledUploads cancelled)?  uploadsCancelled,TResult Function( int commandId,  PassEnded ended)?  passFinished,TResult Function()?  labelsChanged,TResult Function( LogLevel level,  String line)?  logged,required TResult orElse(),}) {final _that = this;
switch (_that) {
case CoreEvent_ViewChanged() when viewChanged != null:
return viewChanged(_that.viewId,_that.from,_that.to,_that.origin);case CoreEvent_NoteChanged() when noteChanged != null:
return noteChanged(_that.noteId,_that.origin);case CoreEvent_StatusChanged() when statusChanged != null:
return statusChanged();case CoreEvent_PhaseChanged() when phaseChanged != null:
return phaseChanged(_that.phase);case CoreEvent_NoticeRaised() when noticeRaised != null:
return noticeRaised(_that.notice);case CoreEvent_DeletedNotesReturned() when deletedNotesReturned != null:
return deletedNotesReturned(_that.noteIds);case CoreEvent_AttachmentsArrived() when attachmentsArrived != null:
return attachmentsArrived(_that.hashes);case CoreEvent_UploadsOrdered() when uploadsOrdered != null:
return uploadsOrdered(_that.orders);case CoreEvent_UploadsCancelled() when uploadsCancelled != null:
return uploadsCancelled(_that.cancelled);case CoreEvent_PassFinished() when passFinished != null:
return passFinished(_that.commandId,_that.ended);case CoreEvent_LabelsChanged() when labelsChanged != null:
return labelsChanged();case CoreEvent_Logged() when logged != null:
return logged(_that.level,_that.line);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( String viewId,  int from,  int to,  Origin origin)  viewChanged,required TResult Function( String noteId,  Origin origin)  noteChanged,required TResult Function()  statusChanged,required TResult Function( Phase phase)  phaseChanged,required TResult Function( Notice notice)  noticeRaised,required TResult Function( List<String> noteIds)  deletedNotesReturned,required TResult Function( List<String> hashes)  attachmentsArrived,required TResult Function( List<UploadOrder> orders)  uploadsOrdered,required TResult Function( CancelledUploads cancelled)  uploadsCancelled,required TResult Function( int commandId,  PassEnded ended)  passFinished,required TResult Function()  labelsChanged,required TResult Function( LogLevel level,  String line)  logged,}) {final _that = this;
switch (_that) {
case CoreEvent_ViewChanged():
return viewChanged(_that.viewId,_that.from,_that.to,_that.origin);case CoreEvent_NoteChanged():
return noteChanged(_that.noteId,_that.origin);case CoreEvent_StatusChanged():
return statusChanged();case CoreEvent_PhaseChanged():
return phaseChanged(_that.phase);case CoreEvent_NoticeRaised():
return noticeRaised(_that.notice);case CoreEvent_DeletedNotesReturned():
return deletedNotesReturned(_that.noteIds);case CoreEvent_AttachmentsArrived():
return attachmentsArrived(_that.hashes);case CoreEvent_UploadsOrdered():
return uploadsOrdered(_that.orders);case CoreEvent_UploadsCancelled():
return uploadsCancelled(_that.cancelled);case CoreEvent_PassFinished():
return passFinished(_that.commandId,_that.ended);case CoreEvent_LabelsChanged():
return labelsChanged();case CoreEvent_Logged():
return logged(_that.level,_that.line);}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( String viewId,  int from,  int to,  Origin origin)?  viewChanged,TResult? Function( String noteId,  Origin origin)?  noteChanged,TResult? Function()?  statusChanged,TResult? Function( Phase phase)?  phaseChanged,TResult? Function( Notice notice)?  noticeRaised,TResult? Function( List<String> noteIds)?  deletedNotesReturned,TResult? Function( List<String> hashes)?  attachmentsArrived,TResult? Function( List<UploadOrder> orders)?  uploadsOrdered,TResult? Function( CancelledUploads cancelled)?  uploadsCancelled,TResult? Function( int commandId,  PassEnded ended)?  passFinished,TResult? Function()?  labelsChanged,TResult? Function( LogLevel level,  String line)?  logged,}) {final _that = this;
switch (_that) {
case CoreEvent_ViewChanged() when viewChanged != null:
return viewChanged(_that.viewId,_that.from,_that.to,_that.origin);case CoreEvent_NoteChanged() when noteChanged != null:
return noteChanged(_that.noteId,_that.origin);case CoreEvent_StatusChanged() when statusChanged != null:
return statusChanged();case CoreEvent_PhaseChanged() when phaseChanged != null:
return phaseChanged(_that.phase);case CoreEvent_NoticeRaised() when noticeRaised != null:
return noticeRaised(_that.notice);case CoreEvent_DeletedNotesReturned() when deletedNotesReturned != null:
return deletedNotesReturned(_that.noteIds);case CoreEvent_AttachmentsArrived() when attachmentsArrived != null:
return attachmentsArrived(_that.hashes);case CoreEvent_UploadsOrdered() when uploadsOrdered != null:
return uploadsOrdered(_that.orders);case CoreEvent_UploadsCancelled() when uploadsCancelled != null:
return uploadsCancelled(_that.cancelled);case CoreEvent_PassFinished() when passFinished != null:
return passFinished(_that.commandId,_that.ended);case CoreEvent_LabelsChanged() when labelsChanged != null:
return labelsChanged();case CoreEvent_Logged() when logged != null:
return logged(_that.level,_that.line);case _:
  return null;

}
}

}

/// @nodoc


class CoreEvent_ViewChanged extends CoreEvent {
  const CoreEvent_ViewChanged({required this.viewId, required this.from, required this.to, required this.origin}): super._();
  

 final  String viewId;
 final  int from;
 final  int to;
 final  Origin origin;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_ViewChangedCopyWith<CoreEvent_ViewChanged> get copyWith => _$CoreEvent_ViewChangedCopyWithImpl<CoreEvent_ViewChanged>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_ViewChanged&&(identical(other.viewId, viewId) || other.viewId == viewId)&&(identical(other.from, from) || other.from == from)&&(identical(other.to, to) || other.to == to)&&(identical(other.origin, origin) || other.origin == origin));
}


@override
int get hashCode => Object.hash(runtimeType,viewId,from,to,origin);

@override
String toString() {
  return 'CoreEvent.viewChanged(viewId: $viewId, from: $from, to: $to, origin: $origin)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_ViewChangedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_ViewChangedCopyWith(CoreEvent_ViewChanged value, $Res Function(CoreEvent_ViewChanged) _then) = _$CoreEvent_ViewChangedCopyWithImpl;
@useResult
$Res call({
 String viewId, int from, int to, Origin origin
});


$OriginCopyWith<$Res> get origin;

}
/// @nodoc
class _$CoreEvent_ViewChangedCopyWithImpl<$Res>
    implements $CoreEvent_ViewChangedCopyWith<$Res> {
  _$CoreEvent_ViewChangedCopyWithImpl(this._self, this._then);

  final CoreEvent_ViewChanged _self;
  final $Res Function(CoreEvent_ViewChanged) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? viewId = null,Object? from = null,Object? to = null,Object? origin = null,}) {
  return _then(CoreEvent_ViewChanged(
viewId: null == viewId ? _self.viewId : viewId // ignore: cast_nullable_to_non_nullable
as String,from: null == from ? _self.from : from // ignore: cast_nullable_to_non_nullable
as int,to: null == to ? _self.to : to // ignore: cast_nullable_to_non_nullable
as int,origin: null == origin ? _self.origin : origin // ignore: cast_nullable_to_non_nullable
as Origin,
  ));
}

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$OriginCopyWith<$Res> get origin {
  
  return $OriginCopyWith<$Res>(_self.origin, (value) {
    return _then(_self.copyWith(origin: value));
  });
}
}

/// @nodoc


class CoreEvent_NoteChanged extends CoreEvent {
  const CoreEvent_NoteChanged({required this.noteId, required this.origin}): super._();
  

 final  String noteId;
 final  Origin origin;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_NoteChangedCopyWith<CoreEvent_NoteChanged> get copyWith => _$CoreEvent_NoteChangedCopyWithImpl<CoreEvent_NoteChanged>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_NoteChanged&&(identical(other.noteId, noteId) || other.noteId == noteId)&&(identical(other.origin, origin) || other.origin == origin));
}


@override
int get hashCode => Object.hash(runtimeType,noteId,origin);

@override
String toString() {
  return 'CoreEvent.noteChanged(noteId: $noteId, origin: $origin)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_NoteChangedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_NoteChangedCopyWith(CoreEvent_NoteChanged value, $Res Function(CoreEvent_NoteChanged) _then) = _$CoreEvent_NoteChangedCopyWithImpl;
@useResult
$Res call({
 String noteId, Origin origin
});


$OriginCopyWith<$Res> get origin;

}
/// @nodoc
class _$CoreEvent_NoteChangedCopyWithImpl<$Res>
    implements $CoreEvent_NoteChangedCopyWith<$Res> {
  _$CoreEvent_NoteChangedCopyWithImpl(this._self, this._then);

  final CoreEvent_NoteChanged _self;
  final $Res Function(CoreEvent_NoteChanged) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,Object? origin = null,}) {
  return _then(CoreEvent_NoteChanged(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,origin: null == origin ? _self.origin : origin // ignore: cast_nullable_to_non_nullable
as Origin,
  ));
}

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$OriginCopyWith<$Res> get origin {
  
  return $OriginCopyWith<$Res>(_self.origin, (value) {
    return _then(_self.copyWith(origin: value));
  });
}
}

/// @nodoc


class CoreEvent_StatusChanged extends CoreEvent {
  const CoreEvent_StatusChanged(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_StatusChanged);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'CoreEvent.statusChanged()';
}


}




/// @nodoc


class CoreEvent_PhaseChanged extends CoreEvent {
  const CoreEvent_PhaseChanged({required this.phase}): super._();
  

 final  Phase phase;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_PhaseChangedCopyWith<CoreEvent_PhaseChanged> get copyWith => _$CoreEvent_PhaseChangedCopyWithImpl<CoreEvent_PhaseChanged>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_PhaseChanged&&(identical(other.phase, phase) || other.phase == phase));
}


@override
int get hashCode => Object.hash(runtimeType,phase);

@override
String toString() {
  return 'CoreEvent.phaseChanged(phase: $phase)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_PhaseChangedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_PhaseChangedCopyWith(CoreEvent_PhaseChanged value, $Res Function(CoreEvent_PhaseChanged) _then) = _$CoreEvent_PhaseChangedCopyWithImpl;
@useResult
$Res call({
 Phase phase
});


$PhaseCopyWith<$Res> get phase;

}
/// @nodoc
class _$CoreEvent_PhaseChangedCopyWithImpl<$Res>
    implements $CoreEvent_PhaseChangedCopyWith<$Res> {
  _$CoreEvent_PhaseChangedCopyWithImpl(this._self, this._then);

  final CoreEvent_PhaseChanged _self;
  final $Res Function(CoreEvent_PhaseChanged) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? phase = null,}) {
  return _then(CoreEvent_PhaseChanged(
phase: null == phase ? _self.phase : phase // ignore: cast_nullable_to_non_nullable
as Phase,
  ));
}

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$PhaseCopyWith<$Res> get phase {
  
  return $PhaseCopyWith<$Res>(_self.phase, (value) {
    return _then(_self.copyWith(phase: value));
  });
}
}

/// @nodoc


class CoreEvent_NoticeRaised extends CoreEvent {
  const CoreEvent_NoticeRaised({required this.notice}): super._();
  

 final  Notice notice;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_NoticeRaisedCopyWith<CoreEvent_NoticeRaised> get copyWith => _$CoreEvent_NoticeRaisedCopyWithImpl<CoreEvent_NoticeRaised>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_NoticeRaised&&(identical(other.notice, notice) || other.notice == notice));
}


@override
int get hashCode => Object.hash(runtimeType,notice);

@override
String toString() {
  return 'CoreEvent.noticeRaised(notice: $notice)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_NoticeRaisedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_NoticeRaisedCopyWith(CoreEvent_NoticeRaised value, $Res Function(CoreEvent_NoticeRaised) _then) = _$CoreEvent_NoticeRaisedCopyWithImpl;
@useResult
$Res call({
 Notice notice
});




}
/// @nodoc
class _$CoreEvent_NoticeRaisedCopyWithImpl<$Res>
    implements $CoreEvent_NoticeRaisedCopyWith<$Res> {
  _$CoreEvent_NoticeRaisedCopyWithImpl(this._self, this._then);

  final CoreEvent_NoticeRaised _self;
  final $Res Function(CoreEvent_NoticeRaised) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? notice = null,}) {
  return _then(CoreEvent_NoticeRaised(
notice: null == notice ? _self.notice : notice // ignore: cast_nullable_to_non_nullable
as Notice,
  ));
}


}

/// @nodoc


class CoreEvent_DeletedNotesReturned extends CoreEvent {
  const CoreEvent_DeletedNotesReturned({required final  List<String> noteIds}): _noteIds = noteIds,super._();
  

 final  List<String> _noteIds;
 List<String> get noteIds {
  if (_noteIds is EqualUnmodifiableListView) return _noteIds;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_noteIds);
}


/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_DeletedNotesReturnedCopyWith<CoreEvent_DeletedNotesReturned> get copyWith => _$CoreEvent_DeletedNotesReturnedCopyWithImpl<CoreEvent_DeletedNotesReturned>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_DeletedNotesReturned&&const DeepCollectionEquality().equals(other._noteIds, _noteIds));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_noteIds));

@override
String toString() {
  return 'CoreEvent.deletedNotesReturned(noteIds: $noteIds)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_DeletedNotesReturnedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_DeletedNotesReturnedCopyWith(CoreEvent_DeletedNotesReturned value, $Res Function(CoreEvent_DeletedNotesReturned) _then) = _$CoreEvent_DeletedNotesReturnedCopyWithImpl;
@useResult
$Res call({
 List<String> noteIds
});




}
/// @nodoc
class _$CoreEvent_DeletedNotesReturnedCopyWithImpl<$Res>
    implements $CoreEvent_DeletedNotesReturnedCopyWith<$Res> {
  _$CoreEvent_DeletedNotesReturnedCopyWithImpl(this._self, this._then);

  final CoreEvent_DeletedNotesReturned _self;
  final $Res Function(CoreEvent_DeletedNotesReturned) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteIds = null,}) {
  return _then(CoreEvent_DeletedNotesReturned(
noteIds: null == noteIds ? _self._noteIds : noteIds // ignore: cast_nullable_to_non_nullable
as List<String>,
  ));
}


}

/// @nodoc


class CoreEvent_AttachmentsArrived extends CoreEvent {
  const CoreEvent_AttachmentsArrived({required final  List<String> hashes}): _hashes = hashes,super._();
  

 final  List<String> _hashes;
 List<String> get hashes {
  if (_hashes is EqualUnmodifiableListView) return _hashes;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_hashes);
}


/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_AttachmentsArrivedCopyWith<CoreEvent_AttachmentsArrived> get copyWith => _$CoreEvent_AttachmentsArrivedCopyWithImpl<CoreEvent_AttachmentsArrived>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_AttachmentsArrived&&const DeepCollectionEquality().equals(other._hashes, _hashes));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_hashes));

@override
String toString() {
  return 'CoreEvent.attachmentsArrived(hashes: $hashes)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_AttachmentsArrivedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_AttachmentsArrivedCopyWith(CoreEvent_AttachmentsArrived value, $Res Function(CoreEvent_AttachmentsArrived) _then) = _$CoreEvent_AttachmentsArrivedCopyWithImpl;
@useResult
$Res call({
 List<String> hashes
});




}
/// @nodoc
class _$CoreEvent_AttachmentsArrivedCopyWithImpl<$Res>
    implements $CoreEvent_AttachmentsArrivedCopyWith<$Res> {
  _$CoreEvent_AttachmentsArrivedCopyWithImpl(this._self, this._then);

  final CoreEvent_AttachmentsArrived _self;
  final $Res Function(CoreEvent_AttachmentsArrived) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? hashes = null,}) {
  return _then(CoreEvent_AttachmentsArrived(
hashes: null == hashes ? _self._hashes : hashes // ignore: cast_nullable_to_non_nullable
as List<String>,
  ));
}


}

/// @nodoc


class CoreEvent_UploadsOrdered extends CoreEvent {
  const CoreEvent_UploadsOrdered({required final  List<UploadOrder> orders}): _orders = orders,super._();
  

 final  List<UploadOrder> _orders;
 List<UploadOrder> get orders {
  if (_orders is EqualUnmodifiableListView) return _orders;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_orders);
}


/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_UploadsOrderedCopyWith<CoreEvent_UploadsOrdered> get copyWith => _$CoreEvent_UploadsOrderedCopyWithImpl<CoreEvent_UploadsOrdered>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_UploadsOrdered&&const DeepCollectionEquality().equals(other._orders, _orders));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_orders));

@override
String toString() {
  return 'CoreEvent.uploadsOrdered(orders: $orders)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_UploadsOrderedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_UploadsOrderedCopyWith(CoreEvent_UploadsOrdered value, $Res Function(CoreEvent_UploadsOrdered) _then) = _$CoreEvent_UploadsOrderedCopyWithImpl;
@useResult
$Res call({
 List<UploadOrder> orders
});




}
/// @nodoc
class _$CoreEvent_UploadsOrderedCopyWithImpl<$Res>
    implements $CoreEvent_UploadsOrderedCopyWith<$Res> {
  _$CoreEvent_UploadsOrderedCopyWithImpl(this._self, this._then);

  final CoreEvent_UploadsOrdered _self;
  final $Res Function(CoreEvent_UploadsOrdered) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? orders = null,}) {
  return _then(CoreEvent_UploadsOrdered(
orders: null == orders ? _self._orders : orders // ignore: cast_nullable_to_non_nullable
as List<UploadOrder>,
  ));
}


}

/// @nodoc


class CoreEvent_UploadsCancelled extends CoreEvent {
  const CoreEvent_UploadsCancelled({required this.cancelled}): super._();
  

 final  CancelledUploads cancelled;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_UploadsCancelledCopyWith<CoreEvent_UploadsCancelled> get copyWith => _$CoreEvent_UploadsCancelledCopyWithImpl<CoreEvent_UploadsCancelled>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_UploadsCancelled&&(identical(other.cancelled, cancelled) || other.cancelled == cancelled));
}


@override
int get hashCode => Object.hash(runtimeType,cancelled);

@override
String toString() {
  return 'CoreEvent.uploadsCancelled(cancelled: $cancelled)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_UploadsCancelledCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_UploadsCancelledCopyWith(CoreEvent_UploadsCancelled value, $Res Function(CoreEvent_UploadsCancelled) _then) = _$CoreEvent_UploadsCancelledCopyWithImpl;
@useResult
$Res call({
 CancelledUploads cancelled
});


$CancelledUploadsCopyWith<$Res> get cancelled;

}
/// @nodoc
class _$CoreEvent_UploadsCancelledCopyWithImpl<$Res>
    implements $CoreEvent_UploadsCancelledCopyWith<$Res> {
  _$CoreEvent_UploadsCancelledCopyWithImpl(this._self, this._then);

  final CoreEvent_UploadsCancelled _self;
  final $Res Function(CoreEvent_UploadsCancelled) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? cancelled = null,}) {
  return _then(CoreEvent_UploadsCancelled(
cancelled: null == cancelled ? _self.cancelled : cancelled // ignore: cast_nullable_to_non_nullable
as CancelledUploads,
  ));
}

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$CancelledUploadsCopyWith<$Res> get cancelled {
  
  return $CancelledUploadsCopyWith<$Res>(_self.cancelled, (value) {
    return _then(_self.copyWith(cancelled: value));
  });
}
}

/// @nodoc


class CoreEvent_PassFinished extends CoreEvent {
  const CoreEvent_PassFinished({required this.commandId, required this.ended}): super._();
  

 final  int commandId;
 final  PassEnded ended;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_PassFinishedCopyWith<CoreEvent_PassFinished> get copyWith => _$CoreEvent_PassFinishedCopyWithImpl<CoreEvent_PassFinished>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_PassFinished&&(identical(other.commandId, commandId) || other.commandId == commandId)&&(identical(other.ended, ended) || other.ended == ended));
}


@override
int get hashCode => Object.hash(runtimeType,commandId,ended);

@override
String toString() {
  return 'CoreEvent.passFinished(commandId: $commandId, ended: $ended)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_PassFinishedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_PassFinishedCopyWith(CoreEvent_PassFinished value, $Res Function(CoreEvent_PassFinished) _then) = _$CoreEvent_PassFinishedCopyWithImpl;
@useResult
$Res call({
 int commandId, PassEnded ended
});


$PassEndedCopyWith<$Res> get ended;

}
/// @nodoc
class _$CoreEvent_PassFinishedCopyWithImpl<$Res>
    implements $CoreEvent_PassFinishedCopyWith<$Res> {
  _$CoreEvent_PassFinishedCopyWithImpl(this._self, this._then);

  final CoreEvent_PassFinished _self;
  final $Res Function(CoreEvent_PassFinished) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? commandId = null,Object? ended = null,}) {
  return _then(CoreEvent_PassFinished(
commandId: null == commandId ? _self.commandId : commandId // ignore: cast_nullable_to_non_nullable
as int,ended: null == ended ? _self.ended : ended // ignore: cast_nullable_to_non_nullable
as PassEnded,
  ));
}

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$PassEndedCopyWith<$Res> get ended {
  
  return $PassEndedCopyWith<$Res>(_self.ended, (value) {
    return _then(_self.copyWith(ended: value));
  });
}
}

/// @nodoc


class CoreEvent_LabelsChanged extends CoreEvent {
  const CoreEvent_LabelsChanged(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_LabelsChanged);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'CoreEvent.labelsChanged()';
}


}




/// @nodoc


class CoreEvent_Logged extends CoreEvent {
  const CoreEvent_Logged({required this.level, required this.line}): super._();
  

 final  LogLevel level;
 final  String line;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$CoreEvent_LoggedCopyWith<CoreEvent_Logged> get copyWith => _$CoreEvent_LoggedCopyWithImpl<CoreEvent_Logged>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is CoreEvent_Logged&&(identical(other.level, level) || other.level == level)&&(identical(other.line, line) || other.line == line));
}


@override
int get hashCode => Object.hash(runtimeType,level,line);

@override
String toString() {
  return 'CoreEvent.logged(level: $level, line: $line)';
}


}

/// @nodoc
abstract mixin class $CoreEvent_LoggedCopyWith<$Res> implements $CoreEventCopyWith<$Res> {
  factory $CoreEvent_LoggedCopyWith(CoreEvent_Logged value, $Res Function(CoreEvent_Logged) _then) = _$CoreEvent_LoggedCopyWithImpl;
@useResult
$Res call({
 LogLevel level, String line
});




}
/// @nodoc
class _$CoreEvent_LoggedCopyWithImpl<$Res>
    implements $CoreEvent_LoggedCopyWith<$Res> {
  _$CoreEvent_LoggedCopyWithImpl(this._self, this._then);

  final CoreEvent_Logged _self;
  final $Res Function(CoreEvent_Logged) _then;

/// Create a copy of CoreEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? level = null,Object? line = null,}) {
  return _then(CoreEvent_Logged(
level: null == level ? _self.level : level // ignore: cast_nullable_to_non_nullable
as LogLevel,line: null == line ? _self.line : line // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc
mixin _$Failure {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure()';
}


}

/// @nodoc
class $FailureCopyWith<$Res>  {
$FailureCopyWith(Failure _, $Res Function(Failure) __);
}


/// Adds pattern-matching-related methods to [Failure].
extension FailurePatterns on Failure {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( Failure_NoSuchView value)?  noSuchView,TResult Function( Failure_NoSuchNote value)?  noSuchNote,TResult Function( Failure_Offline value)?  offline,TResult Function( Failure_ServerUnavailable value)?  serverUnavailable,TResult Function( Failure_UpgradeRequired value)?  upgradeRequired,TResult Function( Failure_SignedOut value)?  signedOut,TResult Function( Failure_AccountFull value)?  accountFull,TResult Function( Failure_NoHeldRow value)?  noHeldRow,TResult Function( Failure_NoSuchNotice value)?  noSuchNotice,TResult Function( Failure_Internal value)?  internal,TResult Function( Failure_NoteNotOpen value)?  noteNotOpen,TResult Function( Failure_NoteNotInTrash value)?  noteNotInTrash,TResult Function( Failure_NoteHasUnreadChange value)?  noteHasUnreadChange,TResult Function( Failure_NoteInTrash value)?  noteInTrash,TResult Function( Failure_NoSuchAnchor value)?  noSuchAnchor,TResult Function( Failure_ViewOutOfDate value)?  viewOutOfDate,TResult Function( Failure_OffsetOutOfRange value)?  offsetOutOfRange,TResult Function( Failure_NoSuchLine value)?  noSuchLine,TResult Function( Failure_NoSuchGap value)?  noSuchGap,TResult Function( Failure_PictureTooLarge value)?  pictureTooLarge,TResult Function( Failure_PictureTooManyPixels value)?  pictureTooManyPixels,TResult Function( Failure_PictureUnreadable value)?  pictureUnreadable,TResult Function( Failure_BlobNotYetStored value)?  blobNotYetStored,TResult Function( Failure_BlobDeleted value)?  blobDeleted,TResult Function( Failure_BlobAddressMismatch value)?  blobAddressMismatch,TResult Function( Failure_NoAccount value)?  noAccount,TResult Function( Failure_AccountNotOpen value)?  accountNotOpen,TResult Function( Failure_AccountAlreadyOpen value)?  accountAlreadyOpen,TResult Function( Failure_PlainHttpNotConfirmed value)?  plainHttpNotConfirmed,TResult Function( Failure_NotAKeepcloneServer value)?  notAKeepcloneServer,TResult Function( Failure_RegistrationClosed value)?  registrationClosed,TResult Function( Failure_InvalidApiKey value)?  invalidApiKey,TResult Function( Failure_SecretRequired value)?  secretRequired,TResult Function( Failure_WrongSecret value)?  wrongSecret,TResult Function( Failure_KeysSetByAnotherDevice value)?  keysSetByAnotherDevice,TResult Function( Failure_AccountHasRecords value)?  accountHasRecords,TResult Function( Failure_KeyringNotHeld value)?  keyringNotHeld,TResult Function( Failure_NoKeyMaterial value)?  noKeyMaterial,TResult Function( Failure_KeysUnusable value)?  keysUnusable,TResult Function( Failure_NoSuchApiKey value)?  noSuchApiKey,TResult Function( Failure_ServerRefused value)?  serverRefused,TResult Function( Failure_SecureStoreUnavailable value)?  secureStoreUnavailable,TResult Function( Failure_SecureStoreRefused value)?  secureStoreRefused,TResult Function( Failure_NoSuchLabel value)?  noSuchLabel,TResult Function( Failure_LabelNotInTrash value)?  labelNotInTrash,TResult Function( Failure_LabelNameEmpty value)?  labelNameEmpty,TResult Function( Failure_LabelNameInUse value)?  labelNameInUse,TResult Function( Failure_NoSuchDevice value)?  noSuchDevice,TResult Function( Failure_ThisDeviceCannotBeRevoked value)?  thisDeviceCannotBeRevoked,TResult Function( Failure_OutOfRange value)?  outOfRange,required TResult orElse(),}){
final _that = this;
switch (_that) {
case Failure_NoSuchView() when noSuchView != null:
return noSuchView(_that);case Failure_NoSuchNote() when noSuchNote != null:
return noSuchNote(_that);case Failure_Offline() when offline != null:
return offline(_that);case Failure_ServerUnavailable() when serverUnavailable != null:
return serverUnavailable(_that);case Failure_UpgradeRequired() when upgradeRequired != null:
return upgradeRequired(_that);case Failure_SignedOut() when signedOut != null:
return signedOut(_that);case Failure_AccountFull() when accountFull != null:
return accountFull(_that);case Failure_NoHeldRow() when noHeldRow != null:
return noHeldRow(_that);case Failure_NoSuchNotice() when noSuchNotice != null:
return noSuchNotice(_that);case Failure_Internal() when internal != null:
return internal(_that);case Failure_NoteNotOpen() when noteNotOpen != null:
return noteNotOpen(_that);case Failure_NoteNotInTrash() when noteNotInTrash != null:
return noteNotInTrash(_that);case Failure_NoteHasUnreadChange() when noteHasUnreadChange != null:
return noteHasUnreadChange(_that);case Failure_NoteInTrash() when noteInTrash != null:
return noteInTrash(_that);case Failure_NoSuchAnchor() when noSuchAnchor != null:
return noSuchAnchor(_that);case Failure_ViewOutOfDate() when viewOutOfDate != null:
return viewOutOfDate(_that);case Failure_OffsetOutOfRange() when offsetOutOfRange != null:
return offsetOutOfRange(_that);case Failure_NoSuchLine() when noSuchLine != null:
return noSuchLine(_that);case Failure_NoSuchGap() when noSuchGap != null:
return noSuchGap(_that);case Failure_PictureTooLarge() when pictureTooLarge != null:
return pictureTooLarge(_that);case Failure_PictureTooManyPixels() when pictureTooManyPixels != null:
return pictureTooManyPixels(_that);case Failure_PictureUnreadable() when pictureUnreadable != null:
return pictureUnreadable(_that);case Failure_BlobNotYetStored() when blobNotYetStored != null:
return blobNotYetStored(_that);case Failure_BlobDeleted() when blobDeleted != null:
return blobDeleted(_that);case Failure_BlobAddressMismatch() when blobAddressMismatch != null:
return blobAddressMismatch(_that);case Failure_NoAccount() when noAccount != null:
return noAccount(_that);case Failure_AccountNotOpen() when accountNotOpen != null:
return accountNotOpen(_that);case Failure_AccountAlreadyOpen() when accountAlreadyOpen != null:
return accountAlreadyOpen(_that);case Failure_PlainHttpNotConfirmed() when plainHttpNotConfirmed != null:
return plainHttpNotConfirmed(_that);case Failure_NotAKeepcloneServer() when notAKeepcloneServer != null:
return notAKeepcloneServer(_that);case Failure_RegistrationClosed() when registrationClosed != null:
return registrationClosed(_that);case Failure_InvalidApiKey() when invalidApiKey != null:
return invalidApiKey(_that);case Failure_SecretRequired() when secretRequired != null:
return secretRequired(_that);case Failure_WrongSecret() when wrongSecret != null:
return wrongSecret(_that);case Failure_KeysSetByAnotherDevice() when keysSetByAnotherDevice != null:
return keysSetByAnotherDevice(_that);case Failure_AccountHasRecords() when accountHasRecords != null:
return accountHasRecords(_that);case Failure_KeyringNotHeld() when keyringNotHeld != null:
return keyringNotHeld(_that);case Failure_NoKeyMaterial() when noKeyMaterial != null:
return noKeyMaterial(_that);case Failure_KeysUnusable() when keysUnusable != null:
return keysUnusable(_that);case Failure_NoSuchApiKey() when noSuchApiKey != null:
return noSuchApiKey(_that);case Failure_ServerRefused() when serverRefused != null:
return serverRefused(_that);case Failure_SecureStoreUnavailable() when secureStoreUnavailable != null:
return secureStoreUnavailable(_that);case Failure_SecureStoreRefused() when secureStoreRefused != null:
return secureStoreRefused(_that);case Failure_NoSuchLabel() when noSuchLabel != null:
return noSuchLabel(_that);case Failure_LabelNotInTrash() when labelNotInTrash != null:
return labelNotInTrash(_that);case Failure_LabelNameEmpty() when labelNameEmpty != null:
return labelNameEmpty(_that);case Failure_LabelNameInUse() when labelNameInUse != null:
return labelNameInUse(_that);case Failure_NoSuchDevice() when noSuchDevice != null:
return noSuchDevice(_that);case Failure_ThisDeviceCannotBeRevoked() when thisDeviceCannotBeRevoked != null:
return thisDeviceCannotBeRevoked(_that);case Failure_OutOfRange() when outOfRange != null:
return outOfRange(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( Failure_NoSuchView value)  noSuchView,required TResult Function( Failure_NoSuchNote value)  noSuchNote,required TResult Function( Failure_Offline value)  offline,required TResult Function( Failure_ServerUnavailable value)  serverUnavailable,required TResult Function( Failure_UpgradeRequired value)  upgradeRequired,required TResult Function( Failure_SignedOut value)  signedOut,required TResult Function( Failure_AccountFull value)  accountFull,required TResult Function( Failure_NoHeldRow value)  noHeldRow,required TResult Function( Failure_NoSuchNotice value)  noSuchNotice,required TResult Function( Failure_Internal value)  internal,required TResult Function( Failure_NoteNotOpen value)  noteNotOpen,required TResult Function( Failure_NoteNotInTrash value)  noteNotInTrash,required TResult Function( Failure_NoteHasUnreadChange value)  noteHasUnreadChange,required TResult Function( Failure_NoteInTrash value)  noteInTrash,required TResult Function( Failure_NoSuchAnchor value)  noSuchAnchor,required TResult Function( Failure_ViewOutOfDate value)  viewOutOfDate,required TResult Function( Failure_OffsetOutOfRange value)  offsetOutOfRange,required TResult Function( Failure_NoSuchLine value)  noSuchLine,required TResult Function( Failure_NoSuchGap value)  noSuchGap,required TResult Function( Failure_PictureTooLarge value)  pictureTooLarge,required TResult Function( Failure_PictureTooManyPixels value)  pictureTooManyPixels,required TResult Function( Failure_PictureUnreadable value)  pictureUnreadable,required TResult Function( Failure_BlobNotYetStored value)  blobNotYetStored,required TResult Function( Failure_BlobDeleted value)  blobDeleted,required TResult Function( Failure_BlobAddressMismatch value)  blobAddressMismatch,required TResult Function( Failure_NoAccount value)  noAccount,required TResult Function( Failure_AccountNotOpen value)  accountNotOpen,required TResult Function( Failure_AccountAlreadyOpen value)  accountAlreadyOpen,required TResult Function( Failure_PlainHttpNotConfirmed value)  plainHttpNotConfirmed,required TResult Function( Failure_NotAKeepcloneServer value)  notAKeepcloneServer,required TResult Function( Failure_RegistrationClosed value)  registrationClosed,required TResult Function( Failure_InvalidApiKey value)  invalidApiKey,required TResult Function( Failure_SecretRequired value)  secretRequired,required TResult Function( Failure_WrongSecret value)  wrongSecret,required TResult Function( Failure_KeysSetByAnotherDevice value)  keysSetByAnotherDevice,required TResult Function( Failure_AccountHasRecords value)  accountHasRecords,required TResult Function( Failure_KeyringNotHeld value)  keyringNotHeld,required TResult Function( Failure_NoKeyMaterial value)  noKeyMaterial,required TResult Function( Failure_KeysUnusable value)  keysUnusable,required TResult Function( Failure_NoSuchApiKey value)  noSuchApiKey,required TResult Function( Failure_ServerRefused value)  serverRefused,required TResult Function( Failure_SecureStoreUnavailable value)  secureStoreUnavailable,required TResult Function( Failure_SecureStoreRefused value)  secureStoreRefused,required TResult Function( Failure_NoSuchLabel value)  noSuchLabel,required TResult Function( Failure_LabelNotInTrash value)  labelNotInTrash,required TResult Function( Failure_LabelNameEmpty value)  labelNameEmpty,required TResult Function( Failure_LabelNameInUse value)  labelNameInUse,required TResult Function( Failure_NoSuchDevice value)  noSuchDevice,required TResult Function( Failure_ThisDeviceCannotBeRevoked value)  thisDeviceCannotBeRevoked,required TResult Function( Failure_OutOfRange value)  outOfRange,}){
final _that = this;
switch (_that) {
case Failure_NoSuchView():
return noSuchView(_that);case Failure_NoSuchNote():
return noSuchNote(_that);case Failure_Offline():
return offline(_that);case Failure_ServerUnavailable():
return serverUnavailable(_that);case Failure_UpgradeRequired():
return upgradeRequired(_that);case Failure_SignedOut():
return signedOut(_that);case Failure_AccountFull():
return accountFull(_that);case Failure_NoHeldRow():
return noHeldRow(_that);case Failure_NoSuchNotice():
return noSuchNotice(_that);case Failure_Internal():
return internal(_that);case Failure_NoteNotOpen():
return noteNotOpen(_that);case Failure_NoteNotInTrash():
return noteNotInTrash(_that);case Failure_NoteHasUnreadChange():
return noteHasUnreadChange(_that);case Failure_NoteInTrash():
return noteInTrash(_that);case Failure_NoSuchAnchor():
return noSuchAnchor(_that);case Failure_ViewOutOfDate():
return viewOutOfDate(_that);case Failure_OffsetOutOfRange():
return offsetOutOfRange(_that);case Failure_NoSuchLine():
return noSuchLine(_that);case Failure_NoSuchGap():
return noSuchGap(_that);case Failure_PictureTooLarge():
return pictureTooLarge(_that);case Failure_PictureTooManyPixels():
return pictureTooManyPixels(_that);case Failure_PictureUnreadable():
return pictureUnreadable(_that);case Failure_BlobNotYetStored():
return blobNotYetStored(_that);case Failure_BlobDeleted():
return blobDeleted(_that);case Failure_BlobAddressMismatch():
return blobAddressMismatch(_that);case Failure_NoAccount():
return noAccount(_that);case Failure_AccountNotOpen():
return accountNotOpen(_that);case Failure_AccountAlreadyOpen():
return accountAlreadyOpen(_that);case Failure_PlainHttpNotConfirmed():
return plainHttpNotConfirmed(_that);case Failure_NotAKeepcloneServer():
return notAKeepcloneServer(_that);case Failure_RegistrationClosed():
return registrationClosed(_that);case Failure_InvalidApiKey():
return invalidApiKey(_that);case Failure_SecretRequired():
return secretRequired(_that);case Failure_WrongSecret():
return wrongSecret(_that);case Failure_KeysSetByAnotherDevice():
return keysSetByAnotherDevice(_that);case Failure_AccountHasRecords():
return accountHasRecords(_that);case Failure_KeyringNotHeld():
return keyringNotHeld(_that);case Failure_NoKeyMaterial():
return noKeyMaterial(_that);case Failure_KeysUnusable():
return keysUnusable(_that);case Failure_NoSuchApiKey():
return noSuchApiKey(_that);case Failure_ServerRefused():
return serverRefused(_that);case Failure_SecureStoreUnavailable():
return secureStoreUnavailable(_that);case Failure_SecureStoreRefused():
return secureStoreRefused(_that);case Failure_NoSuchLabel():
return noSuchLabel(_that);case Failure_LabelNotInTrash():
return labelNotInTrash(_that);case Failure_LabelNameEmpty():
return labelNameEmpty(_that);case Failure_LabelNameInUse():
return labelNameInUse(_that);case Failure_NoSuchDevice():
return noSuchDevice(_that);case Failure_ThisDeviceCannotBeRevoked():
return thisDeviceCannotBeRevoked(_that);case Failure_OutOfRange():
return outOfRange(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( Failure_NoSuchView value)?  noSuchView,TResult? Function( Failure_NoSuchNote value)?  noSuchNote,TResult? Function( Failure_Offline value)?  offline,TResult? Function( Failure_ServerUnavailable value)?  serverUnavailable,TResult? Function( Failure_UpgradeRequired value)?  upgradeRequired,TResult? Function( Failure_SignedOut value)?  signedOut,TResult? Function( Failure_AccountFull value)?  accountFull,TResult? Function( Failure_NoHeldRow value)?  noHeldRow,TResult? Function( Failure_NoSuchNotice value)?  noSuchNotice,TResult? Function( Failure_Internal value)?  internal,TResult? Function( Failure_NoteNotOpen value)?  noteNotOpen,TResult? Function( Failure_NoteNotInTrash value)?  noteNotInTrash,TResult? Function( Failure_NoteHasUnreadChange value)?  noteHasUnreadChange,TResult? Function( Failure_NoteInTrash value)?  noteInTrash,TResult? Function( Failure_NoSuchAnchor value)?  noSuchAnchor,TResult? Function( Failure_ViewOutOfDate value)?  viewOutOfDate,TResult? Function( Failure_OffsetOutOfRange value)?  offsetOutOfRange,TResult? Function( Failure_NoSuchLine value)?  noSuchLine,TResult? Function( Failure_NoSuchGap value)?  noSuchGap,TResult? Function( Failure_PictureTooLarge value)?  pictureTooLarge,TResult? Function( Failure_PictureTooManyPixels value)?  pictureTooManyPixels,TResult? Function( Failure_PictureUnreadable value)?  pictureUnreadable,TResult? Function( Failure_BlobNotYetStored value)?  blobNotYetStored,TResult? Function( Failure_BlobDeleted value)?  blobDeleted,TResult? Function( Failure_BlobAddressMismatch value)?  blobAddressMismatch,TResult? Function( Failure_NoAccount value)?  noAccount,TResult? Function( Failure_AccountNotOpen value)?  accountNotOpen,TResult? Function( Failure_AccountAlreadyOpen value)?  accountAlreadyOpen,TResult? Function( Failure_PlainHttpNotConfirmed value)?  plainHttpNotConfirmed,TResult? Function( Failure_NotAKeepcloneServer value)?  notAKeepcloneServer,TResult? Function( Failure_RegistrationClosed value)?  registrationClosed,TResult? Function( Failure_InvalidApiKey value)?  invalidApiKey,TResult? Function( Failure_SecretRequired value)?  secretRequired,TResult? Function( Failure_WrongSecret value)?  wrongSecret,TResult? Function( Failure_KeysSetByAnotherDevice value)?  keysSetByAnotherDevice,TResult? Function( Failure_AccountHasRecords value)?  accountHasRecords,TResult? Function( Failure_KeyringNotHeld value)?  keyringNotHeld,TResult? Function( Failure_NoKeyMaterial value)?  noKeyMaterial,TResult? Function( Failure_KeysUnusable value)?  keysUnusable,TResult? Function( Failure_NoSuchApiKey value)?  noSuchApiKey,TResult? Function( Failure_ServerRefused value)?  serverRefused,TResult? Function( Failure_SecureStoreUnavailable value)?  secureStoreUnavailable,TResult? Function( Failure_SecureStoreRefused value)?  secureStoreRefused,TResult? Function( Failure_NoSuchLabel value)?  noSuchLabel,TResult? Function( Failure_LabelNotInTrash value)?  labelNotInTrash,TResult? Function( Failure_LabelNameEmpty value)?  labelNameEmpty,TResult? Function( Failure_LabelNameInUse value)?  labelNameInUse,TResult? Function( Failure_NoSuchDevice value)?  noSuchDevice,TResult? Function( Failure_ThisDeviceCannotBeRevoked value)?  thisDeviceCannotBeRevoked,TResult? Function( Failure_OutOfRange value)?  outOfRange,}){
final _that = this;
switch (_that) {
case Failure_NoSuchView() when noSuchView != null:
return noSuchView(_that);case Failure_NoSuchNote() when noSuchNote != null:
return noSuchNote(_that);case Failure_Offline() when offline != null:
return offline(_that);case Failure_ServerUnavailable() when serverUnavailable != null:
return serverUnavailable(_that);case Failure_UpgradeRequired() when upgradeRequired != null:
return upgradeRequired(_that);case Failure_SignedOut() when signedOut != null:
return signedOut(_that);case Failure_AccountFull() when accountFull != null:
return accountFull(_that);case Failure_NoHeldRow() when noHeldRow != null:
return noHeldRow(_that);case Failure_NoSuchNotice() when noSuchNotice != null:
return noSuchNotice(_that);case Failure_Internal() when internal != null:
return internal(_that);case Failure_NoteNotOpen() when noteNotOpen != null:
return noteNotOpen(_that);case Failure_NoteNotInTrash() when noteNotInTrash != null:
return noteNotInTrash(_that);case Failure_NoteHasUnreadChange() when noteHasUnreadChange != null:
return noteHasUnreadChange(_that);case Failure_NoteInTrash() when noteInTrash != null:
return noteInTrash(_that);case Failure_NoSuchAnchor() when noSuchAnchor != null:
return noSuchAnchor(_that);case Failure_ViewOutOfDate() when viewOutOfDate != null:
return viewOutOfDate(_that);case Failure_OffsetOutOfRange() when offsetOutOfRange != null:
return offsetOutOfRange(_that);case Failure_NoSuchLine() when noSuchLine != null:
return noSuchLine(_that);case Failure_NoSuchGap() when noSuchGap != null:
return noSuchGap(_that);case Failure_PictureTooLarge() when pictureTooLarge != null:
return pictureTooLarge(_that);case Failure_PictureTooManyPixels() when pictureTooManyPixels != null:
return pictureTooManyPixels(_that);case Failure_PictureUnreadable() when pictureUnreadable != null:
return pictureUnreadable(_that);case Failure_BlobNotYetStored() when blobNotYetStored != null:
return blobNotYetStored(_that);case Failure_BlobDeleted() when blobDeleted != null:
return blobDeleted(_that);case Failure_BlobAddressMismatch() when blobAddressMismatch != null:
return blobAddressMismatch(_that);case Failure_NoAccount() when noAccount != null:
return noAccount(_that);case Failure_AccountNotOpen() when accountNotOpen != null:
return accountNotOpen(_that);case Failure_AccountAlreadyOpen() when accountAlreadyOpen != null:
return accountAlreadyOpen(_that);case Failure_PlainHttpNotConfirmed() when plainHttpNotConfirmed != null:
return plainHttpNotConfirmed(_that);case Failure_NotAKeepcloneServer() when notAKeepcloneServer != null:
return notAKeepcloneServer(_that);case Failure_RegistrationClosed() when registrationClosed != null:
return registrationClosed(_that);case Failure_InvalidApiKey() when invalidApiKey != null:
return invalidApiKey(_that);case Failure_SecretRequired() when secretRequired != null:
return secretRequired(_that);case Failure_WrongSecret() when wrongSecret != null:
return wrongSecret(_that);case Failure_KeysSetByAnotherDevice() when keysSetByAnotherDevice != null:
return keysSetByAnotherDevice(_that);case Failure_AccountHasRecords() when accountHasRecords != null:
return accountHasRecords(_that);case Failure_KeyringNotHeld() when keyringNotHeld != null:
return keyringNotHeld(_that);case Failure_NoKeyMaterial() when noKeyMaterial != null:
return noKeyMaterial(_that);case Failure_KeysUnusable() when keysUnusable != null:
return keysUnusable(_that);case Failure_NoSuchApiKey() when noSuchApiKey != null:
return noSuchApiKey(_that);case Failure_ServerRefused() when serverRefused != null:
return serverRefused(_that);case Failure_SecureStoreUnavailable() when secureStoreUnavailable != null:
return secureStoreUnavailable(_that);case Failure_SecureStoreRefused() when secureStoreRefused != null:
return secureStoreRefused(_that);case Failure_NoSuchLabel() when noSuchLabel != null:
return noSuchLabel(_that);case Failure_LabelNotInTrash() when labelNotInTrash != null:
return labelNotInTrash(_that);case Failure_LabelNameEmpty() when labelNameEmpty != null:
return labelNameEmpty(_that);case Failure_LabelNameInUse() when labelNameInUse != null:
return labelNameInUse(_that);case Failure_NoSuchDevice() when noSuchDevice != null:
return noSuchDevice(_that);case Failure_ThisDeviceCannotBeRevoked() when thisDeviceCannotBeRevoked != null:
return thisDeviceCannotBeRevoked(_that);case Failure_OutOfRange() when outOfRange != null:
return outOfRange(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( String viewId)?  noSuchView,TResult Function( String noteId)?  noSuchNote,TResult Function()?  offline,TResult Function( int status)?  serverUnavailable,TResult Function( int minApiVersion)?  upgradeRequired,TResult Function()?  signedOut,TResult Function()?  accountFull,TResult Function( String recordId)?  noHeldRow,TResult Function( String copyId)?  noSuchNotice,TResult Function( String message)?  internal,TResult Function( String noteId)?  noteNotOpen,TResult Function( String noteId)?  noteNotInTrash,TResult Function( String noteId)?  noteHasUnreadChange,TResult Function( String noteId)?  noteInTrash,TResult Function( int anchorId)?  noSuchAnchor,TResult Function( String noteId,  int view,  int held)?  viewOutOfDate,TResult Function( int at,  int end,  int length)?  offsetOutOfRange,TResult Function( int line,  int lines)?  noSuchLine,TResult Function( int gap,  int gaps)?  noSuchGap,TResult Function( int sizeBytes,  int limitBytes)?  pictureTooLarge,TResult Function( int pixels,  int limitPixels)?  pictureTooManyPixels,TResult Function( String reason)?  pictureUnreadable,TResult Function( String hash)?  blobNotYetStored,TResult Function( String hash)?  blobDeleted,TResult Function( String expected,  String actual)?  blobAddressMismatch,TResult Function()?  noAccount,TResult Function()?  accountNotOpen,TResult Function()?  accountAlreadyOpen,TResult Function()?  plainHttpNotConfirmed,TResult Function()?  notAKeepcloneServer,TResult Function()?  registrationClosed,TResult Function()?  invalidApiKey,TResult Function()?  secretRequired,TResult Function()?  wrongSecret,TResult Function()?  keysSetByAnotherDevice,TResult Function()?  accountHasRecords,TResult Function()?  keyringNotHeld,TResult Function()?  noKeyMaterial,TResult Function()?  keysUnusable,TResult Function( String keyId)?  noSuchApiKey,TResult Function( int status,  String error)?  serverRefused,TResult Function( String message)?  secureStoreUnavailable,TResult Function( String message)?  secureStoreRefused,TResult Function( String labelId)?  noSuchLabel,TResult Function( String labelId)?  labelNotInTrash,TResult Function()?  labelNameEmpty,TResult Function( String name,  String labelId)?  labelNameInUse,TResult Function( String deviceRowId)?  noSuchDevice,TResult Function()?  thisDeviceCannotBeRevoked,TResult Function( PlatformInt64 value,  PlatformInt64 least,  PlatformInt64 most)?  outOfRange,required TResult orElse(),}) {final _that = this;
switch (_that) {
case Failure_NoSuchView() when noSuchView != null:
return noSuchView(_that.viewId);case Failure_NoSuchNote() when noSuchNote != null:
return noSuchNote(_that.noteId);case Failure_Offline() when offline != null:
return offline();case Failure_ServerUnavailable() when serverUnavailable != null:
return serverUnavailable(_that.status);case Failure_UpgradeRequired() when upgradeRequired != null:
return upgradeRequired(_that.minApiVersion);case Failure_SignedOut() when signedOut != null:
return signedOut();case Failure_AccountFull() when accountFull != null:
return accountFull();case Failure_NoHeldRow() when noHeldRow != null:
return noHeldRow(_that.recordId);case Failure_NoSuchNotice() when noSuchNotice != null:
return noSuchNotice(_that.copyId);case Failure_Internal() when internal != null:
return internal(_that.message);case Failure_NoteNotOpen() when noteNotOpen != null:
return noteNotOpen(_that.noteId);case Failure_NoteNotInTrash() when noteNotInTrash != null:
return noteNotInTrash(_that.noteId);case Failure_NoteHasUnreadChange() when noteHasUnreadChange != null:
return noteHasUnreadChange(_that.noteId);case Failure_NoteInTrash() when noteInTrash != null:
return noteInTrash(_that.noteId);case Failure_NoSuchAnchor() when noSuchAnchor != null:
return noSuchAnchor(_that.anchorId);case Failure_ViewOutOfDate() when viewOutOfDate != null:
return viewOutOfDate(_that.noteId,_that.view,_that.held);case Failure_OffsetOutOfRange() when offsetOutOfRange != null:
return offsetOutOfRange(_that.at,_that.end,_that.length);case Failure_NoSuchLine() when noSuchLine != null:
return noSuchLine(_that.line,_that.lines);case Failure_NoSuchGap() when noSuchGap != null:
return noSuchGap(_that.gap,_that.gaps);case Failure_PictureTooLarge() when pictureTooLarge != null:
return pictureTooLarge(_that.sizeBytes,_that.limitBytes);case Failure_PictureTooManyPixels() when pictureTooManyPixels != null:
return pictureTooManyPixels(_that.pixels,_that.limitPixels);case Failure_PictureUnreadable() when pictureUnreadable != null:
return pictureUnreadable(_that.reason);case Failure_BlobNotYetStored() when blobNotYetStored != null:
return blobNotYetStored(_that.hash);case Failure_BlobDeleted() when blobDeleted != null:
return blobDeleted(_that.hash);case Failure_BlobAddressMismatch() when blobAddressMismatch != null:
return blobAddressMismatch(_that.expected,_that.actual);case Failure_NoAccount() when noAccount != null:
return noAccount();case Failure_AccountNotOpen() when accountNotOpen != null:
return accountNotOpen();case Failure_AccountAlreadyOpen() when accountAlreadyOpen != null:
return accountAlreadyOpen();case Failure_PlainHttpNotConfirmed() when plainHttpNotConfirmed != null:
return plainHttpNotConfirmed();case Failure_NotAKeepcloneServer() when notAKeepcloneServer != null:
return notAKeepcloneServer();case Failure_RegistrationClosed() when registrationClosed != null:
return registrationClosed();case Failure_InvalidApiKey() when invalidApiKey != null:
return invalidApiKey();case Failure_SecretRequired() when secretRequired != null:
return secretRequired();case Failure_WrongSecret() when wrongSecret != null:
return wrongSecret();case Failure_KeysSetByAnotherDevice() when keysSetByAnotherDevice != null:
return keysSetByAnotherDevice();case Failure_AccountHasRecords() when accountHasRecords != null:
return accountHasRecords();case Failure_KeyringNotHeld() when keyringNotHeld != null:
return keyringNotHeld();case Failure_NoKeyMaterial() when noKeyMaterial != null:
return noKeyMaterial();case Failure_KeysUnusable() when keysUnusable != null:
return keysUnusable();case Failure_NoSuchApiKey() when noSuchApiKey != null:
return noSuchApiKey(_that.keyId);case Failure_ServerRefused() when serverRefused != null:
return serverRefused(_that.status,_that.error);case Failure_SecureStoreUnavailable() when secureStoreUnavailable != null:
return secureStoreUnavailable(_that.message);case Failure_SecureStoreRefused() when secureStoreRefused != null:
return secureStoreRefused(_that.message);case Failure_NoSuchLabel() when noSuchLabel != null:
return noSuchLabel(_that.labelId);case Failure_LabelNotInTrash() when labelNotInTrash != null:
return labelNotInTrash(_that.labelId);case Failure_LabelNameEmpty() when labelNameEmpty != null:
return labelNameEmpty();case Failure_LabelNameInUse() when labelNameInUse != null:
return labelNameInUse(_that.name,_that.labelId);case Failure_NoSuchDevice() when noSuchDevice != null:
return noSuchDevice(_that.deviceRowId);case Failure_ThisDeviceCannotBeRevoked() when thisDeviceCannotBeRevoked != null:
return thisDeviceCannotBeRevoked();case Failure_OutOfRange() when outOfRange != null:
return outOfRange(_that.value,_that.least,_that.most);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( String viewId)  noSuchView,required TResult Function( String noteId)  noSuchNote,required TResult Function()  offline,required TResult Function( int status)  serverUnavailable,required TResult Function( int minApiVersion)  upgradeRequired,required TResult Function()  signedOut,required TResult Function()  accountFull,required TResult Function( String recordId)  noHeldRow,required TResult Function( String copyId)  noSuchNotice,required TResult Function( String message)  internal,required TResult Function( String noteId)  noteNotOpen,required TResult Function( String noteId)  noteNotInTrash,required TResult Function( String noteId)  noteHasUnreadChange,required TResult Function( String noteId)  noteInTrash,required TResult Function( int anchorId)  noSuchAnchor,required TResult Function( String noteId,  int view,  int held)  viewOutOfDate,required TResult Function( int at,  int end,  int length)  offsetOutOfRange,required TResult Function( int line,  int lines)  noSuchLine,required TResult Function( int gap,  int gaps)  noSuchGap,required TResult Function( int sizeBytes,  int limitBytes)  pictureTooLarge,required TResult Function( int pixels,  int limitPixels)  pictureTooManyPixels,required TResult Function( String reason)  pictureUnreadable,required TResult Function( String hash)  blobNotYetStored,required TResult Function( String hash)  blobDeleted,required TResult Function( String expected,  String actual)  blobAddressMismatch,required TResult Function()  noAccount,required TResult Function()  accountNotOpen,required TResult Function()  accountAlreadyOpen,required TResult Function()  plainHttpNotConfirmed,required TResult Function()  notAKeepcloneServer,required TResult Function()  registrationClosed,required TResult Function()  invalidApiKey,required TResult Function()  secretRequired,required TResult Function()  wrongSecret,required TResult Function()  keysSetByAnotherDevice,required TResult Function()  accountHasRecords,required TResult Function()  keyringNotHeld,required TResult Function()  noKeyMaterial,required TResult Function()  keysUnusable,required TResult Function( String keyId)  noSuchApiKey,required TResult Function( int status,  String error)  serverRefused,required TResult Function( String message)  secureStoreUnavailable,required TResult Function( String message)  secureStoreRefused,required TResult Function( String labelId)  noSuchLabel,required TResult Function( String labelId)  labelNotInTrash,required TResult Function()  labelNameEmpty,required TResult Function( String name,  String labelId)  labelNameInUse,required TResult Function( String deviceRowId)  noSuchDevice,required TResult Function()  thisDeviceCannotBeRevoked,required TResult Function( PlatformInt64 value,  PlatformInt64 least,  PlatformInt64 most)  outOfRange,}) {final _that = this;
switch (_that) {
case Failure_NoSuchView():
return noSuchView(_that.viewId);case Failure_NoSuchNote():
return noSuchNote(_that.noteId);case Failure_Offline():
return offline();case Failure_ServerUnavailable():
return serverUnavailable(_that.status);case Failure_UpgradeRequired():
return upgradeRequired(_that.minApiVersion);case Failure_SignedOut():
return signedOut();case Failure_AccountFull():
return accountFull();case Failure_NoHeldRow():
return noHeldRow(_that.recordId);case Failure_NoSuchNotice():
return noSuchNotice(_that.copyId);case Failure_Internal():
return internal(_that.message);case Failure_NoteNotOpen():
return noteNotOpen(_that.noteId);case Failure_NoteNotInTrash():
return noteNotInTrash(_that.noteId);case Failure_NoteHasUnreadChange():
return noteHasUnreadChange(_that.noteId);case Failure_NoteInTrash():
return noteInTrash(_that.noteId);case Failure_NoSuchAnchor():
return noSuchAnchor(_that.anchorId);case Failure_ViewOutOfDate():
return viewOutOfDate(_that.noteId,_that.view,_that.held);case Failure_OffsetOutOfRange():
return offsetOutOfRange(_that.at,_that.end,_that.length);case Failure_NoSuchLine():
return noSuchLine(_that.line,_that.lines);case Failure_NoSuchGap():
return noSuchGap(_that.gap,_that.gaps);case Failure_PictureTooLarge():
return pictureTooLarge(_that.sizeBytes,_that.limitBytes);case Failure_PictureTooManyPixels():
return pictureTooManyPixels(_that.pixels,_that.limitPixels);case Failure_PictureUnreadable():
return pictureUnreadable(_that.reason);case Failure_BlobNotYetStored():
return blobNotYetStored(_that.hash);case Failure_BlobDeleted():
return blobDeleted(_that.hash);case Failure_BlobAddressMismatch():
return blobAddressMismatch(_that.expected,_that.actual);case Failure_NoAccount():
return noAccount();case Failure_AccountNotOpen():
return accountNotOpen();case Failure_AccountAlreadyOpen():
return accountAlreadyOpen();case Failure_PlainHttpNotConfirmed():
return plainHttpNotConfirmed();case Failure_NotAKeepcloneServer():
return notAKeepcloneServer();case Failure_RegistrationClosed():
return registrationClosed();case Failure_InvalidApiKey():
return invalidApiKey();case Failure_SecretRequired():
return secretRequired();case Failure_WrongSecret():
return wrongSecret();case Failure_KeysSetByAnotherDevice():
return keysSetByAnotherDevice();case Failure_AccountHasRecords():
return accountHasRecords();case Failure_KeyringNotHeld():
return keyringNotHeld();case Failure_NoKeyMaterial():
return noKeyMaterial();case Failure_KeysUnusable():
return keysUnusable();case Failure_NoSuchApiKey():
return noSuchApiKey(_that.keyId);case Failure_ServerRefused():
return serverRefused(_that.status,_that.error);case Failure_SecureStoreUnavailable():
return secureStoreUnavailable(_that.message);case Failure_SecureStoreRefused():
return secureStoreRefused(_that.message);case Failure_NoSuchLabel():
return noSuchLabel(_that.labelId);case Failure_LabelNotInTrash():
return labelNotInTrash(_that.labelId);case Failure_LabelNameEmpty():
return labelNameEmpty();case Failure_LabelNameInUse():
return labelNameInUse(_that.name,_that.labelId);case Failure_NoSuchDevice():
return noSuchDevice(_that.deviceRowId);case Failure_ThisDeviceCannotBeRevoked():
return thisDeviceCannotBeRevoked();case Failure_OutOfRange():
return outOfRange(_that.value,_that.least,_that.most);}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( String viewId)?  noSuchView,TResult? Function( String noteId)?  noSuchNote,TResult? Function()?  offline,TResult? Function( int status)?  serverUnavailable,TResult? Function( int minApiVersion)?  upgradeRequired,TResult? Function()?  signedOut,TResult? Function()?  accountFull,TResult? Function( String recordId)?  noHeldRow,TResult? Function( String copyId)?  noSuchNotice,TResult? Function( String message)?  internal,TResult? Function( String noteId)?  noteNotOpen,TResult? Function( String noteId)?  noteNotInTrash,TResult? Function( String noteId)?  noteHasUnreadChange,TResult? Function( String noteId)?  noteInTrash,TResult? Function( int anchorId)?  noSuchAnchor,TResult? Function( String noteId,  int view,  int held)?  viewOutOfDate,TResult? Function( int at,  int end,  int length)?  offsetOutOfRange,TResult? Function( int line,  int lines)?  noSuchLine,TResult? Function( int gap,  int gaps)?  noSuchGap,TResult? Function( int sizeBytes,  int limitBytes)?  pictureTooLarge,TResult? Function( int pixels,  int limitPixels)?  pictureTooManyPixels,TResult? Function( String reason)?  pictureUnreadable,TResult? Function( String hash)?  blobNotYetStored,TResult? Function( String hash)?  blobDeleted,TResult? Function( String expected,  String actual)?  blobAddressMismatch,TResult? Function()?  noAccount,TResult? Function()?  accountNotOpen,TResult? Function()?  accountAlreadyOpen,TResult? Function()?  plainHttpNotConfirmed,TResult? Function()?  notAKeepcloneServer,TResult? Function()?  registrationClosed,TResult? Function()?  invalidApiKey,TResult? Function()?  secretRequired,TResult? Function()?  wrongSecret,TResult? Function()?  keysSetByAnotherDevice,TResult? Function()?  accountHasRecords,TResult? Function()?  keyringNotHeld,TResult? Function()?  noKeyMaterial,TResult? Function()?  keysUnusable,TResult? Function( String keyId)?  noSuchApiKey,TResult? Function( int status,  String error)?  serverRefused,TResult? Function( String message)?  secureStoreUnavailable,TResult? Function( String message)?  secureStoreRefused,TResult? Function( String labelId)?  noSuchLabel,TResult? Function( String labelId)?  labelNotInTrash,TResult? Function()?  labelNameEmpty,TResult? Function( String name,  String labelId)?  labelNameInUse,TResult? Function( String deviceRowId)?  noSuchDevice,TResult? Function()?  thisDeviceCannotBeRevoked,TResult? Function( PlatformInt64 value,  PlatformInt64 least,  PlatformInt64 most)?  outOfRange,}) {final _that = this;
switch (_that) {
case Failure_NoSuchView() when noSuchView != null:
return noSuchView(_that.viewId);case Failure_NoSuchNote() when noSuchNote != null:
return noSuchNote(_that.noteId);case Failure_Offline() when offline != null:
return offline();case Failure_ServerUnavailable() when serverUnavailable != null:
return serverUnavailable(_that.status);case Failure_UpgradeRequired() when upgradeRequired != null:
return upgradeRequired(_that.minApiVersion);case Failure_SignedOut() when signedOut != null:
return signedOut();case Failure_AccountFull() when accountFull != null:
return accountFull();case Failure_NoHeldRow() when noHeldRow != null:
return noHeldRow(_that.recordId);case Failure_NoSuchNotice() when noSuchNotice != null:
return noSuchNotice(_that.copyId);case Failure_Internal() when internal != null:
return internal(_that.message);case Failure_NoteNotOpen() when noteNotOpen != null:
return noteNotOpen(_that.noteId);case Failure_NoteNotInTrash() when noteNotInTrash != null:
return noteNotInTrash(_that.noteId);case Failure_NoteHasUnreadChange() when noteHasUnreadChange != null:
return noteHasUnreadChange(_that.noteId);case Failure_NoteInTrash() when noteInTrash != null:
return noteInTrash(_that.noteId);case Failure_NoSuchAnchor() when noSuchAnchor != null:
return noSuchAnchor(_that.anchorId);case Failure_ViewOutOfDate() when viewOutOfDate != null:
return viewOutOfDate(_that.noteId,_that.view,_that.held);case Failure_OffsetOutOfRange() when offsetOutOfRange != null:
return offsetOutOfRange(_that.at,_that.end,_that.length);case Failure_NoSuchLine() when noSuchLine != null:
return noSuchLine(_that.line,_that.lines);case Failure_NoSuchGap() when noSuchGap != null:
return noSuchGap(_that.gap,_that.gaps);case Failure_PictureTooLarge() when pictureTooLarge != null:
return pictureTooLarge(_that.sizeBytes,_that.limitBytes);case Failure_PictureTooManyPixels() when pictureTooManyPixels != null:
return pictureTooManyPixels(_that.pixels,_that.limitPixels);case Failure_PictureUnreadable() when pictureUnreadable != null:
return pictureUnreadable(_that.reason);case Failure_BlobNotYetStored() when blobNotYetStored != null:
return blobNotYetStored(_that.hash);case Failure_BlobDeleted() when blobDeleted != null:
return blobDeleted(_that.hash);case Failure_BlobAddressMismatch() when blobAddressMismatch != null:
return blobAddressMismatch(_that.expected,_that.actual);case Failure_NoAccount() when noAccount != null:
return noAccount();case Failure_AccountNotOpen() when accountNotOpen != null:
return accountNotOpen();case Failure_AccountAlreadyOpen() when accountAlreadyOpen != null:
return accountAlreadyOpen();case Failure_PlainHttpNotConfirmed() when plainHttpNotConfirmed != null:
return plainHttpNotConfirmed();case Failure_NotAKeepcloneServer() when notAKeepcloneServer != null:
return notAKeepcloneServer();case Failure_RegistrationClosed() when registrationClosed != null:
return registrationClosed();case Failure_InvalidApiKey() when invalidApiKey != null:
return invalidApiKey();case Failure_SecretRequired() when secretRequired != null:
return secretRequired();case Failure_WrongSecret() when wrongSecret != null:
return wrongSecret();case Failure_KeysSetByAnotherDevice() when keysSetByAnotherDevice != null:
return keysSetByAnotherDevice();case Failure_AccountHasRecords() when accountHasRecords != null:
return accountHasRecords();case Failure_KeyringNotHeld() when keyringNotHeld != null:
return keyringNotHeld();case Failure_NoKeyMaterial() when noKeyMaterial != null:
return noKeyMaterial();case Failure_KeysUnusable() when keysUnusable != null:
return keysUnusable();case Failure_NoSuchApiKey() when noSuchApiKey != null:
return noSuchApiKey(_that.keyId);case Failure_ServerRefused() when serverRefused != null:
return serverRefused(_that.status,_that.error);case Failure_SecureStoreUnavailable() when secureStoreUnavailable != null:
return secureStoreUnavailable(_that.message);case Failure_SecureStoreRefused() when secureStoreRefused != null:
return secureStoreRefused(_that.message);case Failure_NoSuchLabel() when noSuchLabel != null:
return noSuchLabel(_that.labelId);case Failure_LabelNotInTrash() when labelNotInTrash != null:
return labelNotInTrash(_that.labelId);case Failure_LabelNameEmpty() when labelNameEmpty != null:
return labelNameEmpty();case Failure_LabelNameInUse() when labelNameInUse != null:
return labelNameInUse(_that.name,_that.labelId);case Failure_NoSuchDevice() when noSuchDevice != null:
return noSuchDevice(_that.deviceRowId);case Failure_ThisDeviceCannotBeRevoked() when thisDeviceCannotBeRevoked != null:
return thisDeviceCannotBeRevoked();case Failure_OutOfRange() when outOfRange != null:
return outOfRange(_that.value,_that.least,_that.most);case _:
  return null;

}
}

}

/// @nodoc


class Failure_NoSuchView extends Failure {
  const Failure_NoSuchView({required this.viewId}): super._();
  

 final  String viewId;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_NoSuchViewCopyWith<Failure_NoSuchView> get copyWith => _$Failure_NoSuchViewCopyWithImpl<Failure_NoSuchView>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NoSuchView&&(identical(other.viewId, viewId) || other.viewId == viewId));
}


@override
int get hashCode => Object.hash(runtimeType,viewId);

@override
String toString() {
  return 'Failure.noSuchView(viewId: $viewId)';
}


}

/// @nodoc
abstract mixin class $Failure_NoSuchViewCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_NoSuchViewCopyWith(Failure_NoSuchView value, $Res Function(Failure_NoSuchView) _then) = _$Failure_NoSuchViewCopyWithImpl;
@useResult
$Res call({
 String viewId
});




}
/// @nodoc
class _$Failure_NoSuchViewCopyWithImpl<$Res>
    implements $Failure_NoSuchViewCopyWith<$Res> {
  _$Failure_NoSuchViewCopyWithImpl(this._self, this._then);

  final Failure_NoSuchView _self;
  final $Res Function(Failure_NoSuchView) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? viewId = null,}) {
  return _then(Failure_NoSuchView(
viewId: null == viewId ? _self.viewId : viewId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_NoSuchNote extends Failure {
  const Failure_NoSuchNote({required this.noteId}): super._();
  

 final  String noteId;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_NoSuchNoteCopyWith<Failure_NoSuchNote> get copyWith => _$Failure_NoSuchNoteCopyWithImpl<Failure_NoSuchNote>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NoSuchNote&&(identical(other.noteId, noteId) || other.noteId == noteId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId);

@override
String toString() {
  return 'Failure.noSuchNote(noteId: $noteId)';
}


}

/// @nodoc
abstract mixin class $Failure_NoSuchNoteCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_NoSuchNoteCopyWith(Failure_NoSuchNote value, $Res Function(Failure_NoSuchNote) _then) = _$Failure_NoSuchNoteCopyWithImpl;
@useResult
$Res call({
 String noteId
});




}
/// @nodoc
class _$Failure_NoSuchNoteCopyWithImpl<$Res>
    implements $Failure_NoSuchNoteCopyWith<$Res> {
  _$Failure_NoSuchNoteCopyWithImpl(this._self, this._then);

  final Failure_NoSuchNote _self;
  final $Res Function(Failure_NoSuchNote) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,}) {
  return _then(Failure_NoSuchNote(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_Offline extends Failure {
  const Failure_Offline(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_Offline);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.offline()';
}


}




/// @nodoc


class Failure_ServerUnavailable extends Failure {
  const Failure_ServerUnavailable({required this.status}): super._();
  

 final  int status;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_ServerUnavailableCopyWith<Failure_ServerUnavailable> get copyWith => _$Failure_ServerUnavailableCopyWithImpl<Failure_ServerUnavailable>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_ServerUnavailable&&(identical(other.status, status) || other.status == status));
}


@override
int get hashCode => Object.hash(runtimeType,status);

@override
String toString() {
  return 'Failure.serverUnavailable(status: $status)';
}


}

/// @nodoc
abstract mixin class $Failure_ServerUnavailableCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_ServerUnavailableCopyWith(Failure_ServerUnavailable value, $Res Function(Failure_ServerUnavailable) _then) = _$Failure_ServerUnavailableCopyWithImpl;
@useResult
$Res call({
 int status
});




}
/// @nodoc
class _$Failure_ServerUnavailableCopyWithImpl<$Res>
    implements $Failure_ServerUnavailableCopyWith<$Res> {
  _$Failure_ServerUnavailableCopyWithImpl(this._self, this._then);

  final Failure_ServerUnavailable _self;
  final $Res Function(Failure_ServerUnavailable) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? status = null,}) {
  return _then(Failure_ServerUnavailable(
status: null == status ? _self.status : status // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Failure_UpgradeRequired extends Failure {
  const Failure_UpgradeRequired({required this.minApiVersion}): super._();
  

 final  int minApiVersion;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_UpgradeRequiredCopyWith<Failure_UpgradeRequired> get copyWith => _$Failure_UpgradeRequiredCopyWithImpl<Failure_UpgradeRequired>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_UpgradeRequired&&(identical(other.minApiVersion, minApiVersion) || other.minApiVersion == minApiVersion));
}


@override
int get hashCode => Object.hash(runtimeType,minApiVersion);

@override
String toString() {
  return 'Failure.upgradeRequired(minApiVersion: $minApiVersion)';
}


}

/// @nodoc
abstract mixin class $Failure_UpgradeRequiredCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_UpgradeRequiredCopyWith(Failure_UpgradeRequired value, $Res Function(Failure_UpgradeRequired) _then) = _$Failure_UpgradeRequiredCopyWithImpl;
@useResult
$Res call({
 int minApiVersion
});




}
/// @nodoc
class _$Failure_UpgradeRequiredCopyWithImpl<$Res>
    implements $Failure_UpgradeRequiredCopyWith<$Res> {
  _$Failure_UpgradeRequiredCopyWithImpl(this._self, this._then);

  final Failure_UpgradeRequired _self;
  final $Res Function(Failure_UpgradeRequired) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? minApiVersion = null,}) {
  return _then(Failure_UpgradeRequired(
minApiVersion: null == minApiVersion ? _self.minApiVersion : minApiVersion // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Failure_SignedOut extends Failure {
  const Failure_SignedOut(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_SignedOut);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.signedOut()';
}


}




/// @nodoc


class Failure_AccountFull extends Failure {
  const Failure_AccountFull(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_AccountFull);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.accountFull()';
}


}




/// @nodoc


class Failure_NoHeldRow extends Failure {
  const Failure_NoHeldRow({required this.recordId}): super._();
  

 final  String recordId;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_NoHeldRowCopyWith<Failure_NoHeldRow> get copyWith => _$Failure_NoHeldRowCopyWithImpl<Failure_NoHeldRow>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NoHeldRow&&(identical(other.recordId, recordId) || other.recordId == recordId));
}


@override
int get hashCode => Object.hash(runtimeType,recordId);

@override
String toString() {
  return 'Failure.noHeldRow(recordId: $recordId)';
}


}

/// @nodoc
abstract mixin class $Failure_NoHeldRowCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_NoHeldRowCopyWith(Failure_NoHeldRow value, $Res Function(Failure_NoHeldRow) _then) = _$Failure_NoHeldRowCopyWithImpl;
@useResult
$Res call({
 String recordId
});




}
/// @nodoc
class _$Failure_NoHeldRowCopyWithImpl<$Res>
    implements $Failure_NoHeldRowCopyWith<$Res> {
  _$Failure_NoHeldRowCopyWithImpl(this._self, this._then);

  final Failure_NoHeldRow _self;
  final $Res Function(Failure_NoHeldRow) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? recordId = null,}) {
  return _then(Failure_NoHeldRow(
recordId: null == recordId ? _self.recordId : recordId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_NoSuchNotice extends Failure {
  const Failure_NoSuchNotice({required this.copyId}): super._();
  

 final  String copyId;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_NoSuchNoticeCopyWith<Failure_NoSuchNotice> get copyWith => _$Failure_NoSuchNoticeCopyWithImpl<Failure_NoSuchNotice>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NoSuchNotice&&(identical(other.copyId, copyId) || other.copyId == copyId));
}


@override
int get hashCode => Object.hash(runtimeType,copyId);

@override
String toString() {
  return 'Failure.noSuchNotice(copyId: $copyId)';
}


}

/// @nodoc
abstract mixin class $Failure_NoSuchNoticeCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_NoSuchNoticeCopyWith(Failure_NoSuchNotice value, $Res Function(Failure_NoSuchNotice) _then) = _$Failure_NoSuchNoticeCopyWithImpl;
@useResult
$Res call({
 String copyId
});




}
/// @nodoc
class _$Failure_NoSuchNoticeCopyWithImpl<$Res>
    implements $Failure_NoSuchNoticeCopyWith<$Res> {
  _$Failure_NoSuchNoticeCopyWithImpl(this._self, this._then);

  final Failure_NoSuchNotice _self;
  final $Res Function(Failure_NoSuchNotice) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? copyId = null,}) {
  return _then(Failure_NoSuchNotice(
copyId: null == copyId ? _self.copyId : copyId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_Internal extends Failure {
  const Failure_Internal({required this.message}): super._();
  

 final  String message;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_InternalCopyWith<Failure_Internal> get copyWith => _$Failure_InternalCopyWithImpl<Failure_Internal>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_Internal&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode => Object.hash(runtimeType,message);

@override
String toString() {
  return 'Failure.internal(message: $message)';
}


}

/// @nodoc
abstract mixin class $Failure_InternalCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_InternalCopyWith(Failure_Internal value, $Res Function(Failure_Internal) _then) = _$Failure_InternalCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$Failure_InternalCopyWithImpl<$Res>
    implements $Failure_InternalCopyWith<$Res> {
  _$Failure_InternalCopyWithImpl(this._self, this._then);

  final Failure_Internal _self;
  final $Res Function(Failure_Internal) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(Failure_Internal(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_NoteNotOpen extends Failure {
  const Failure_NoteNotOpen({required this.noteId}): super._();
  

 final  String noteId;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_NoteNotOpenCopyWith<Failure_NoteNotOpen> get copyWith => _$Failure_NoteNotOpenCopyWithImpl<Failure_NoteNotOpen>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NoteNotOpen&&(identical(other.noteId, noteId) || other.noteId == noteId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId);

@override
String toString() {
  return 'Failure.noteNotOpen(noteId: $noteId)';
}


}

/// @nodoc
abstract mixin class $Failure_NoteNotOpenCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_NoteNotOpenCopyWith(Failure_NoteNotOpen value, $Res Function(Failure_NoteNotOpen) _then) = _$Failure_NoteNotOpenCopyWithImpl;
@useResult
$Res call({
 String noteId
});




}
/// @nodoc
class _$Failure_NoteNotOpenCopyWithImpl<$Res>
    implements $Failure_NoteNotOpenCopyWith<$Res> {
  _$Failure_NoteNotOpenCopyWithImpl(this._self, this._then);

  final Failure_NoteNotOpen _self;
  final $Res Function(Failure_NoteNotOpen) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,}) {
  return _then(Failure_NoteNotOpen(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_NoteNotInTrash extends Failure {
  const Failure_NoteNotInTrash({required this.noteId}): super._();
  

 final  String noteId;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_NoteNotInTrashCopyWith<Failure_NoteNotInTrash> get copyWith => _$Failure_NoteNotInTrashCopyWithImpl<Failure_NoteNotInTrash>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NoteNotInTrash&&(identical(other.noteId, noteId) || other.noteId == noteId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId);

@override
String toString() {
  return 'Failure.noteNotInTrash(noteId: $noteId)';
}


}

/// @nodoc
abstract mixin class $Failure_NoteNotInTrashCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_NoteNotInTrashCopyWith(Failure_NoteNotInTrash value, $Res Function(Failure_NoteNotInTrash) _then) = _$Failure_NoteNotInTrashCopyWithImpl;
@useResult
$Res call({
 String noteId
});




}
/// @nodoc
class _$Failure_NoteNotInTrashCopyWithImpl<$Res>
    implements $Failure_NoteNotInTrashCopyWith<$Res> {
  _$Failure_NoteNotInTrashCopyWithImpl(this._self, this._then);

  final Failure_NoteNotInTrash _self;
  final $Res Function(Failure_NoteNotInTrash) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,}) {
  return _then(Failure_NoteNotInTrash(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_NoteHasUnreadChange extends Failure {
  const Failure_NoteHasUnreadChange({required this.noteId}): super._();
  

 final  String noteId;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_NoteHasUnreadChangeCopyWith<Failure_NoteHasUnreadChange> get copyWith => _$Failure_NoteHasUnreadChangeCopyWithImpl<Failure_NoteHasUnreadChange>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NoteHasUnreadChange&&(identical(other.noteId, noteId) || other.noteId == noteId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId);

@override
String toString() {
  return 'Failure.noteHasUnreadChange(noteId: $noteId)';
}


}

/// @nodoc
abstract mixin class $Failure_NoteHasUnreadChangeCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_NoteHasUnreadChangeCopyWith(Failure_NoteHasUnreadChange value, $Res Function(Failure_NoteHasUnreadChange) _then) = _$Failure_NoteHasUnreadChangeCopyWithImpl;
@useResult
$Res call({
 String noteId
});




}
/// @nodoc
class _$Failure_NoteHasUnreadChangeCopyWithImpl<$Res>
    implements $Failure_NoteHasUnreadChangeCopyWith<$Res> {
  _$Failure_NoteHasUnreadChangeCopyWithImpl(this._self, this._then);

  final Failure_NoteHasUnreadChange _self;
  final $Res Function(Failure_NoteHasUnreadChange) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,}) {
  return _then(Failure_NoteHasUnreadChange(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_NoteInTrash extends Failure {
  const Failure_NoteInTrash({required this.noteId}): super._();
  

 final  String noteId;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_NoteInTrashCopyWith<Failure_NoteInTrash> get copyWith => _$Failure_NoteInTrashCopyWithImpl<Failure_NoteInTrash>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NoteInTrash&&(identical(other.noteId, noteId) || other.noteId == noteId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId);

@override
String toString() {
  return 'Failure.noteInTrash(noteId: $noteId)';
}


}

/// @nodoc
abstract mixin class $Failure_NoteInTrashCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_NoteInTrashCopyWith(Failure_NoteInTrash value, $Res Function(Failure_NoteInTrash) _then) = _$Failure_NoteInTrashCopyWithImpl;
@useResult
$Res call({
 String noteId
});




}
/// @nodoc
class _$Failure_NoteInTrashCopyWithImpl<$Res>
    implements $Failure_NoteInTrashCopyWith<$Res> {
  _$Failure_NoteInTrashCopyWithImpl(this._self, this._then);

  final Failure_NoteInTrash _self;
  final $Res Function(Failure_NoteInTrash) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,}) {
  return _then(Failure_NoteInTrash(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_NoSuchAnchor extends Failure {
  const Failure_NoSuchAnchor({required this.anchorId}): super._();
  

 final  int anchorId;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_NoSuchAnchorCopyWith<Failure_NoSuchAnchor> get copyWith => _$Failure_NoSuchAnchorCopyWithImpl<Failure_NoSuchAnchor>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NoSuchAnchor&&(identical(other.anchorId, anchorId) || other.anchorId == anchorId));
}


@override
int get hashCode => Object.hash(runtimeType,anchorId);

@override
String toString() {
  return 'Failure.noSuchAnchor(anchorId: $anchorId)';
}


}

/// @nodoc
abstract mixin class $Failure_NoSuchAnchorCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_NoSuchAnchorCopyWith(Failure_NoSuchAnchor value, $Res Function(Failure_NoSuchAnchor) _then) = _$Failure_NoSuchAnchorCopyWithImpl;
@useResult
$Res call({
 int anchorId
});




}
/// @nodoc
class _$Failure_NoSuchAnchorCopyWithImpl<$Res>
    implements $Failure_NoSuchAnchorCopyWith<$Res> {
  _$Failure_NoSuchAnchorCopyWithImpl(this._self, this._then);

  final Failure_NoSuchAnchor _self;
  final $Res Function(Failure_NoSuchAnchor) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? anchorId = null,}) {
  return _then(Failure_NoSuchAnchor(
anchorId: null == anchorId ? _self.anchorId : anchorId // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Failure_ViewOutOfDate extends Failure {
  const Failure_ViewOutOfDate({required this.noteId, required this.view, required this.held}): super._();
  

 final  String noteId;
 final  int view;
/// The view the core holds now.
 final  int held;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_ViewOutOfDateCopyWith<Failure_ViewOutOfDate> get copyWith => _$Failure_ViewOutOfDateCopyWithImpl<Failure_ViewOutOfDate>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_ViewOutOfDate&&(identical(other.noteId, noteId) || other.noteId == noteId)&&(identical(other.view, view) || other.view == view)&&(identical(other.held, held) || other.held == held));
}


@override
int get hashCode => Object.hash(runtimeType,noteId,view,held);

@override
String toString() {
  return 'Failure.viewOutOfDate(noteId: $noteId, view: $view, held: $held)';
}


}

/// @nodoc
abstract mixin class $Failure_ViewOutOfDateCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_ViewOutOfDateCopyWith(Failure_ViewOutOfDate value, $Res Function(Failure_ViewOutOfDate) _then) = _$Failure_ViewOutOfDateCopyWithImpl;
@useResult
$Res call({
 String noteId, int view, int held
});




}
/// @nodoc
class _$Failure_ViewOutOfDateCopyWithImpl<$Res>
    implements $Failure_ViewOutOfDateCopyWith<$Res> {
  _$Failure_ViewOutOfDateCopyWithImpl(this._self, this._then);

  final Failure_ViewOutOfDate _self;
  final $Res Function(Failure_ViewOutOfDate) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,Object? view = null,Object? held = null,}) {
  return _then(Failure_ViewOutOfDate(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,view: null == view ? _self.view : view // ignore: cast_nullable_to_non_nullable
as int,held: null == held ? _self.held : held // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Failure_OffsetOutOfRange extends Failure {
  const Failure_OffsetOutOfRange({required this.at, required this.end, required this.length}): super._();
  

 final  int at;
 final  int end;
 final  int length;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_OffsetOutOfRangeCopyWith<Failure_OffsetOutOfRange> get copyWith => _$Failure_OffsetOutOfRangeCopyWithImpl<Failure_OffsetOutOfRange>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_OffsetOutOfRange&&(identical(other.at, at) || other.at == at)&&(identical(other.end, end) || other.end == end)&&(identical(other.length, length) || other.length == length));
}


@override
int get hashCode => Object.hash(runtimeType,at,end,length);

@override
String toString() {
  return 'Failure.offsetOutOfRange(at: $at, end: $end, length: $length)';
}


}

/// @nodoc
abstract mixin class $Failure_OffsetOutOfRangeCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_OffsetOutOfRangeCopyWith(Failure_OffsetOutOfRange value, $Res Function(Failure_OffsetOutOfRange) _then) = _$Failure_OffsetOutOfRangeCopyWithImpl;
@useResult
$Res call({
 int at, int end, int length
});




}
/// @nodoc
class _$Failure_OffsetOutOfRangeCopyWithImpl<$Res>
    implements $Failure_OffsetOutOfRangeCopyWith<$Res> {
  _$Failure_OffsetOutOfRangeCopyWithImpl(this._self, this._then);

  final Failure_OffsetOutOfRange _self;
  final $Res Function(Failure_OffsetOutOfRange) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? at = null,Object? end = null,Object? length = null,}) {
  return _then(Failure_OffsetOutOfRange(
at: null == at ? _self.at : at // ignore: cast_nullable_to_non_nullable
as int,end: null == end ? _self.end : end // ignore: cast_nullable_to_non_nullable
as int,length: null == length ? _self.length : length // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Failure_NoSuchLine extends Failure {
  const Failure_NoSuchLine({required this.line, required this.lines}): super._();
  

 final  int line;
 final  int lines;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_NoSuchLineCopyWith<Failure_NoSuchLine> get copyWith => _$Failure_NoSuchLineCopyWithImpl<Failure_NoSuchLine>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NoSuchLine&&(identical(other.line, line) || other.line == line)&&(identical(other.lines, lines) || other.lines == lines));
}


@override
int get hashCode => Object.hash(runtimeType,line,lines);

@override
String toString() {
  return 'Failure.noSuchLine(line: $line, lines: $lines)';
}


}

/// @nodoc
abstract mixin class $Failure_NoSuchLineCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_NoSuchLineCopyWith(Failure_NoSuchLine value, $Res Function(Failure_NoSuchLine) _then) = _$Failure_NoSuchLineCopyWithImpl;
@useResult
$Res call({
 int line, int lines
});




}
/// @nodoc
class _$Failure_NoSuchLineCopyWithImpl<$Res>
    implements $Failure_NoSuchLineCopyWith<$Res> {
  _$Failure_NoSuchLineCopyWithImpl(this._self, this._then);

  final Failure_NoSuchLine _self;
  final $Res Function(Failure_NoSuchLine) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? line = null,Object? lines = null,}) {
  return _then(Failure_NoSuchLine(
line: null == line ? _self.line : line // ignore: cast_nullable_to_non_nullable
as int,lines: null == lines ? _self.lines : lines // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Failure_NoSuchGap extends Failure {
  const Failure_NoSuchGap({required this.gap, required this.gaps}): super._();
  

 final  int gap;
 final  int gaps;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_NoSuchGapCopyWith<Failure_NoSuchGap> get copyWith => _$Failure_NoSuchGapCopyWithImpl<Failure_NoSuchGap>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NoSuchGap&&(identical(other.gap, gap) || other.gap == gap)&&(identical(other.gaps, gaps) || other.gaps == gaps));
}


@override
int get hashCode => Object.hash(runtimeType,gap,gaps);

@override
String toString() {
  return 'Failure.noSuchGap(gap: $gap, gaps: $gaps)';
}


}

/// @nodoc
abstract mixin class $Failure_NoSuchGapCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_NoSuchGapCopyWith(Failure_NoSuchGap value, $Res Function(Failure_NoSuchGap) _then) = _$Failure_NoSuchGapCopyWithImpl;
@useResult
$Res call({
 int gap, int gaps
});




}
/// @nodoc
class _$Failure_NoSuchGapCopyWithImpl<$Res>
    implements $Failure_NoSuchGapCopyWith<$Res> {
  _$Failure_NoSuchGapCopyWithImpl(this._self, this._then);

  final Failure_NoSuchGap _self;
  final $Res Function(Failure_NoSuchGap) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? gap = null,Object? gaps = null,}) {
  return _then(Failure_NoSuchGap(
gap: null == gap ? _self.gap : gap // ignore: cast_nullable_to_non_nullable
as int,gaps: null == gaps ? _self.gaps : gaps // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Failure_PictureTooLarge extends Failure {
  const Failure_PictureTooLarge({required this.sizeBytes, required this.limitBytes}): super._();
  

 final  int sizeBytes;
 final  int limitBytes;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_PictureTooLargeCopyWith<Failure_PictureTooLarge> get copyWith => _$Failure_PictureTooLargeCopyWithImpl<Failure_PictureTooLarge>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_PictureTooLarge&&(identical(other.sizeBytes, sizeBytes) || other.sizeBytes == sizeBytes)&&(identical(other.limitBytes, limitBytes) || other.limitBytes == limitBytes));
}


@override
int get hashCode => Object.hash(runtimeType,sizeBytes,limitBytes);

@override
String toString() {
  return 'Failure.pictureTooLarge(sizeBytes: $sizeBytes, limitBytes: $limitBytes)';
}


}

/// @nodoc
abstract mixin class $Failure_PictureTooLargeCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_PictureTooLargeCopyWith(Failure_PictureTooLarge value, $Res Function(Failure_PictureTooLarge) _then) = _$Failure_PictureTooLargeCopyWithImpl;
@useResult
$Res call({
 int sizeBytes, int limitBytes
});




}
/// @nodoc
class _$Failure_PictureTooLargeCopyWithImpl<$Res>
    implements $Failure_PictureTooLargeCopyWith<$Res> {
  _$Failure_PictureTooLargeCopyWithImpl(this._self, this._then);

  final Failure_PictureTooLarge _self;
  final $Res Function(Failure_PictureTooLarge) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? sizeBytes = null,Object? limitBytes = null,}) {
  return _then(Failure_PictureTooLarge(
sizeBytes: null == sizeBytes ? _self.sizeBytes : sizeBytes // ignore: cast_nullable_to_non_nullable
as int,limitBytes: null == limitBytes ? _self.limitBytes : limitBytes // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Failure_PictureTooManyPixels extends Failure {
  const Failure_PictureTooManyPixels({required this.pixels, required this.limitPixels}): super._();
  

 final  int pixels;
 final  int limitPixels;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_PictureTooManyPixelsCopyWith<Failure_PictureTooManyPixels> get copyWith => _$Failure_PictureTooManyPixelsCopyWithImpl<Failure_PictureTooManyPixels>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_PictureTooManyPixels&&(identical(other.pixels, pixels) || other.pixels == pixels)&&(identical(other.limitPixels, limitPixels) || other.limitPixels == limitPixels));
}


@override
int get hashCode => Object.hash(runtimeType,pixels,limitPixels);

@override
String toString() {
  return 'Failure.pictureTooManyPixels(pixels: $pixels, limitPixels: $limitPixels)';
}


}

/// @nodoc
abstract mixin class $Failure_PictureTooManyPixelsCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_PictureTooManyPixelsCopyWith(Failure_PictureTooManyPixels value, $Res Function(Failure_PictureTooManyPixels) _then) = _$Failure_PictureTooManyPixelsCopyWithImpl;
@useResult
$Res call({
 int pixels, int limitPixels
});




}
/// @nodoc
class _$Failure_PictureTooManyPixelsCopyWithImpl<$Res>
    implements $Failure_PictureTooManyPixelsCopyWith<$Res> {
  _$Failure_PictureTooManyPixelsCopyWithImpl(this._self, this._then);

  final Failure_PictureTooManyPixels _self;
  final $Res Function(Failure_PictureTooManyPixels) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? pixels = null,Object? limitPixels = null,}) {
  return _then(Failure_PictureTooManyPixels(
pixels: null == pixels ? _self.pixels : pixels // ignore: cast_nullable_to_non_nullable
as int,limitPixels: null == limitPixels ? _self.limitPixels : limitPixels // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Failure_PictureUnreadable extends Failure {
  const Failure_PictureUnreadable({required this.reason}): super._();
  

 final  String reason;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_PictureUnreadableCopyWith<Failure_PictureUnreadable> get copyWith => _$Failure_PictureUnreadableCopyWithImpl<Failure_PictureUnreadable>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_PictureUnreadable&&(identical(other.reason, reason) || other.reason == reason));
}


@override
int get hashCode => Object.hash(runtimeType,reason);

@override
String toString() {
  return 'Failure.pictureUnreadable(reason: $reason)';
}


}

/// @nodoc
abstract mixin class $Failure_PictureUnreadableCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_PictureUnreadableCopyWith(Failure_PictureUnreadable value, $Res Function(Failure_PictureUnreadable) _then) = _$Failure_PictureUnreadableCopyWithImpl;
@useResult
$Res call({
 String reason
});




}
/// @nodoc
class _$Failure_PictureUnreadableCopyWithImpl<$Res>
    implements $Failure_PictureUnreadableCopyWith<$Res> {
  _$Failure_PictureUnreadableCopyWithImpl(this._self, this._then);

  final Failure_PictureUnreadable _self;
  final $Res Function(Failure_PictureUnreadable) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? reason = null,}) {
  return _then(Failure_PictureUnreadable(
reason: null == reason ? _self.reason : reason // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_BlobNotYetStored extends Failure {
  const Failure_BlobNotYetStored({required this.hash}): super._();
  

 final  String hash;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_BlobNotYetStoredCopyWith<Failure_BlobNotYetStored> get copyWith => _$Failure_BlobNotYetStoredCopyWithImpl<Failure_BlobNotYetStored>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_BlobNotYetStored&&(identical(other.hash, hash) || other.hash == hash));
}


@override
int get hashCode => Object.hash(runtimeType,hash);

@override
String toString() {
  return 'Failure.blobNotYetStored(hash: $hash)';
}


}

/// @nodoc
abstract mixin class $Failure_BlobNotYetStoredCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_BlobNotYetStoredCopyWith(Failure_BlobNotYetStored value, $Res Function(Failure_BlobNotYetStored) _then) = _$Failure_BlobNotYetStoredCopyWithImpl;
@useResult
$Res call({
 String hash
});




}
/// @nodoc
class _$Failure_BlobNotYetStoredCopyWithImpl<$Res>
    implements $Failure_BlobNotYetStoredCopyWith<$Res> {
  _$Failure_BlobNotYetStoredCopyWithImpl(this._self, this._then);

  final Failure_BlobNotYetStored _self;
  final $Res Function(Failure_BlobNotYetStored) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? hash = null,}) {
  return _then(Failure_BlobNotYetStored(
hash: null == hash ? _self.hash : hash // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_BlobDeleted extends Failure {
  const Failure_BlobDeleted({required this.hash}): super._();
  

 final  String hash;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_BlobDeletedCopyWith<Failure_BlobDeleted> get copyWith => _$Failure_BlobDeletedCopyWithImpl<Failure_BlobDeleted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_BlobDeleted&&(identical(other.hash, hash) || other.hash == hash));
}


@override
int get hashCode => Object.hash(runtimeType,hash);

@override
String toString() {
  return 'Failure.blobDeleted(hash: $hash)';
}


}

/// @nodoc
abstract mixin class $Failure_BlobDeletedCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_BlobDeletedCopyWith(Failure_BlobDeleted value, $Res Function(Failure_BlobDeleted) _then) = _$Failure_BlobDeletedCopyWithImpl;
@useResult
$Res call({
 String hash
});




}
/// @nodoc
class _$Failure_BlobDeletedCopyWithImpl<$Res>
    implements $Failure_BlobDeletedCopyWith<$Res> {
  _$Failure_BlobDeletedCopyWithImpl(this._self, this._then);

  final Failure_BlobDeleted _self;
  final $Res Function(Failure_BlobDeleted) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? hash = null,}) {
  return _then(Failure_BlobDeleted(
hash: null == hash ? _self.hash : hash // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_BlobAddressMismatch extends Failure {
  const Failure_BlobAddressMismatch({required this.expected, required this.actual}): super._();
  

 final  String expected;
 final  String actual;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_BlobAddressMismatchCopyWith<Failure_BlobAddressMismatch> get copyWith => _$Failure_BlobAddressMismatchCopyWithImpl<Failure_BlobAddressMismatch>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_BlobAddressMismatch&&(identical(other.expected, expected) || other.expected == expected)&&(identical(other.actual, actual) || other.actual == actual));
}


@override
int get hashCode => Object.hash(runtimeType,expected,actual);

@override
String toString() {
  return 'Failure.blobAddressMismatch(expected: $expected, actual: $actual)';
}


}

/// @nodoc
abstract mixin class $Failure_BlobAddressMismatchCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_BlobAddressMismatchCopyWith(Failure_BlobAddressMismatch value, $Res Function(Failure_BlobAddressMismatch) _then) = _$Failure_BlobAddressMismatchCopyWithImpl;
@useResult
$Res call({
 String expected, String actual
});




}
/// @nodoc
class _$Failure_BlobAddressMismatchCopyWithImpl<$Res>
    implements $Failure_BlobAddressMismatchCopyWith<$Res> {
  _$Failure_BlobAddressMismatchCopyWithImpl(this._self, this._then);

  final Failure_BlobAddressMismatch _self;
  final $Res Function(Failure_BlobAddressMismatch) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? expected = null,Object? actual = null,}) {
  return _then(Failure_BlobAddressMismatch(
expected: null == expected ? _self.expected : expected // ignore: cast_nullable_to_non_nullable
as String,actual: null == actual ? _self.actual : actual // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_NoAccount extends Failure {
  const Failure_NoAccount(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NoAccount);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.noAccount()';
}


}




/// @nodoc


class Failure_AccountNotOpen extends Failure {
  const Failure_AccountNotOpen(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_AccountNotOpen);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.accountNotOpen()';
}


}




/// @nodoc


class Failure_AccountAlreadyOpen extends Failure {
  const Failure_AccountAlreadyOpen(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_AccountAlreadyOpen);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.accountAlreadyOpen()';
}


}




/// @nodoc


class Failure_PlainHttpNotConfirmed extends Failure {
  const Failure_PlainHttpNotConfirmed(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_PlainHttpNotConfirmed);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.plainHttpNotConfirmed()';
}


}




/// @nodoc


class Failure_NotAKeepcloneServer extends Failure {
  const Failure_NotAKeepcloneServer(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NotAKeepcloneServer);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.notAKeepcloneServer()';
}


}




/// @nodoc


class Failure_RegistrationClosed extends Failure {
  const Failure_RegistrationClosed(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_RegistrationClosed);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.registrationClosed()';
}


}




/// @nodoc


class Failure_InvalidApiKey extends Failure {
  const Failure_InvalidApiKey(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_InvalidApiKey);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.invalidApiKey()';
}


}




/// @nodoc


class Failure_SecretRequired extends Failure {
  const Failure_SecretRequired(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_SecretRequired);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.secretRequired()';
}


}




/// @nodoc


class Failure_WrongSecret extends Failure {
  const Failure_WrongSecret(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_WrongSecret);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.wrongSecret()';
}


}




/// @nodoc


class Failure_KeysSetByAnotherDevice extends Failure {
  const Failure_KeysSetByAnotherDevice(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_KeysSetByAnotherDevice);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.keysSetByAnotherDevice()';
}


}




/// @nodoc


class Failure_AccountHasRecords extends Failure {
  const Failure_AccountHasRecords(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_AccountHasRecords);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.accountHasRecords()';
}


}




/// @nodoc


class Failure_KeyringNotHeld extends Failure {
  const Failure_KeyringNotHeld(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_KeyringNotHeld);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.keyringNotHeld()';
}


}




/// @nodoc


class Failure_NoKeyMaterial extends Failure {
  const Failure_NoKeyMaterial(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NoKeyMaterial);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.noKeyMaterial()';
}


}




/// @nodoc


class Failure_KeysUnusable extends Failure {
  const Failure_KeysUnusable(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_KeysUnusable);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.keysUnusable()';
}


}




/// @nodoc


class Failure_NoSuchApiKey extends Failure {
  const Failure_NoSuchApiKey({required this.keyId}): super._();
  

 final  String keyId;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_NoSuchApiKeyCopyWith<Failure_NoSuchApiKey> get copyWith => _$Failure_NoSuchApiKeyCopyWithImpl<Failure_NoSuchApiKey>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NoSuchApiKey&&(identical(other.keyId, keyId) || other.keyId == keyId));
}


@override
int get hashCode => Object.hash(runtimeType,keyId);

@override
String toString() {
  return 'Failure.noSuchApiKey(keyId: $keyId)';
}


}

/// @nodoc
abstract mixin class $Failure_NoSuchApiKeyCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_NoSuchApiKeyCopyWith(Failure_NoSuchApiKey value, $Res Function(Failure_NoSuchApiKey) _then) = _$Failure_NoSuchApiKeyCopyWithImpl;
@useResult
$Res call({
 String keyId
});




}
/// @nodoc
class _$Failure_NoSuchApiKeyCopyWithImpl<$Res>
    implements $Failure_NoSuchApiKeyCopyWith<$Res> {
  _$Failure_NoSuchApiKeyCopyWithImpl(this._self, this._then);

  final Failure_NoSuchApiKey _self;
  final $Res Function(Failure_NoSuchApiKey) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? keyId = null,}) {
  return _then(Failure_NoSuchApiKey(
keyId: null == keyId ? _self.keyId : keyId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_ServerRefused extends Failure {
  const Failure_ServerRefused({required this.status, required this.error}): super._();
  

 final  int status;
 final  String error;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_ServerRefusedCopyWith<Failure_ServerRefused> get copyWith => _$Failure_ServerRefusedCopyWithImpl<Failure_ServerRefused>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_ServerRefused&&(identical(other.status, status) || other.status == status)&&(identical(other.error, error) || other.error == error));
}


@override
int get hashCode => Object.hash(runtimeType,status,error);

@override
String toString() {
  return 'Failure.serverRefused(status: $status, error: $error)';
}


}

/// @nodoc
abstract mixin class $Failure_ServerRefusedCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_ServerRefusedCopyWith(Failure_ServerRefused value, $Res Function(Failure_ServerRefused) _then) = _$Failure_ServerRefusedCopyWithImpl;
@useResult
$Res call({
 int status, String error
});




}
/// @nodoc
class _$Failure_ServerRefusedCopyWithImpl<$Res>
    implements $Failure_ServerRefusedCopyWith<$Res> {
  _$Failure_ServerRefusedCopyWithImpl(this._self, this._then);

  final Failure_ServerRefused _self;
  final $Res Function(Failure_ServerRefused) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? status = null,Object? error = null,}) {
  return _then(Failure_ServerRefused(
status: null == status ? _self.status : status // ignore: cast_nullable_to_non_nullable
as int,error: null == error ? _self.error : error // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_SecureStoreUnavailable extends Failure {
  const Failure_SecureStoreUnavailable({required this.message}): super._();
  

 final  String message;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_SecureStoreUnavailableCopyWith<Failure_SecureStoreUnavailable> get copyWith => _$Failure_SecureStoreUnavailableCopyWithImpl<Failure_SecureStoreUnavailable>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_SecureStoreUnavailable&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode => Object.hash(runtimeType,message);

@override
String toString() {
  return 'Failure.secureStoreUnavailable(message: $message)';
}


}

/// @nodoc
abstract mixin class $Failure_SecureStoreUnavailableCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_SecureStoreUnavailableCopyWith(Failure_SecureStoreUnavailable value, $Res Function(Failure_SecureStoreUnavailable) _then) = _$Failure_SecureStoreUnavailableCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$Failure_SecureStoreUnavailableCopyWithImpl<$Res>
    implements $Failure_SecureStoreUnavailableCopyWith<$Res> {
  _$Failure_SecureStoreUnavailableCopyWithImpl(this._self, this._then);

  final Failure_SecureStoreUnavailable _self;
  final $Res Function(Failure_SecureStoreUnavailable) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(Failure_SecureStoreUnavailable(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_SecureStoreRefused extends Failure {
  const Failure_SecureStoreRefused({required this.message}): super._();
  

 final  String message;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_SecureStoreRefusedCopyWith<Failure_SecureStoreRefused> get copyWith => _$Failure_SecureStoreRefusedCopyWithImpl<Failure_SecureStoreRefused>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_SecureStoreRefused&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode => Object.hash(runtimeType,message);

@override
String toString() {
  return 'Failure.secureStoreRefused(message: $message)';
}


}

/// @nodoc
abstract mixin class $Failure_SecureStoreRefusedCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_SecureStoreRefusedCopyWith(Failure_SecureStoreRefused value, $Res Function(Failure_SecureStoreRefused) _then) = _$Failure_SecureStoreRefusedCopyWithImpl;
@useResult
$Res call({
 String message
});




}
/// @nodoc
class _$Failure_SecureStoreRefusedCopyWithImpl<$Res>
    implements $Failure_SecureStoreRefusedCopyWith<$Res> {
  _$Failure_SecureStoreRefusedCopyWithImpl(this._self, this._then);

  final Failure_SecureStoreRefused _self;
  final $Res Function(Failure_SecureStoreRefused) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,}) {
  return _then(Failure_SecureStoreRefused(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_NoSuchLabel extends Failure {
  const Failure_NoSuchLabel({required this.labelId}): super._();
  

 final  String labelId;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_NoSuchLabelCopyWith<Failure_NoSuchLabel> get copyWith => _$Failure_NoSuchLabelCopyWithImpl<Failure_NoSuchLabel>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NoSuchLabel&&(identical(other.labelId, labelId) || other.labelId == labelId));
}


@override
int get hashCode => Object.hash(runtimeType,labelId);

@override
String toString() {
  return 'Failure.noSuchLabel(labelId: $labelId)';
}


}

/// @nodoc
abstract mixin class $Failure_NoSuchLabelCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_NoSuchLabelCopyWith(Failure_NoSuchLabel value, $Res Function(Failure_NoSuchLabel) _then) = _$Failure_NoSuchLabelCopyWithImpl;
@useResult
$Res call({
 String labelId
});




}
/// @nodoc
class _$Failure_NoSuchLabelCopyWithImpl<$Res>
    implements $Failure_NoSuchLabelCopyWith<$Res> {
  _$Failure_NoSuchLabelCopyWithImpl(this._self, this._then);

  final Failure_NoSuchLabel _self;
  final $Res Function(Failure_NoSuchLabel) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? labelId = null,}) {
  return _then(Failure_NoSuchLabel(
labelId: null == labelId ? _self.labelId : labelId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_LabelNotInTrash extends Failure {
  const Failure_LabelNotInTrash({required this.labelId}): super._();
  

 final  String labelId;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_LabelNotInTrashCopyWith<Failure_LabelNotInTrash> get copyWith => _$Failure_LabelNotInTrashCopyWithImpl<Failure_LabelNotInTrash>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_LabelNotInTrash&&(identical(other.labelId, labelId) || other.labelId == labelId));
}


@override
int get hashCode => Object.hash(runtimeType,labelId);

@override
String toString() {
  return 'Failure.labelNotInTrash(labelId: $labelId)';
}


}

/// @nodoc
abstract mixin class $Failure_LabelNotInTrashCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_LabelNotInTrashCopyWith(Failure_LabelNotInTrash value, $Res Function(Failure_LabelNotInTrash) _then) = _$Failure_LabelNotInTrashCopyWithImpl;
@useResult
$Res call({
 String labelId
});




}
/// @nodoc
class _$Failure_LabelNotInTrashCopyWithImpl<$Res>
    implements $Failure_LabelNotInTrashCopyWith<$Res> {
  _$Failure_LabelNotInTrashCopyWithImpl(this._self, this._then);

  final Failure_LabelNotInTrash _self;
  final $Res Function(Failure_LabelNotInTrash) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? labelId = null,}) {
  return _then(Failure_LabelNotInTrash(
labelId: null == labelId ? _self.labelId : labelId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_LabelNameEmpty extends Failure {
  const Failure_LabelNameEmpty(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_LabelNameEmpty);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.labelNameEmpty()';
}


}




/// @nodoc


class Failure_LabelNameInUse extends Failure {
  const Failure_LabelNameInUse({required this.name, required this.labelId}): super._();
  

 final  String name;
 final  String labelId;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_LabelNameInUseCopyWith<Failure_LabelNameInUse> get copyWith => _$Failure_LabelNameInUseCopyWithImpl<Failure_LabelNameInUse>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_LabelNameInUse&&(identical(other.name, name) || other.name == name)&&(identical(other.labelId, labelId) || other.labelId == labelId));
}


@override
int get hashCode => Object.hash(runtimeType,name,labelId);

@override
String toString() {
  return 'Failure.labelNameInUse(name: $name, labelId: $labelId)';
}


}

/// @nodoc
abstract mixin class $Failure_LabelNameInUseCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_LabelNameInUseCopyWith(Failure_LabelNameInUse value, $Res Function(Failure_LabelNameInUse) _then) = _$Failure_LabelNameInUseCopyWithImpl;
@useResult
$Res call({
 String name, String labelId
});




}
/// @nodoc
class _$Failure_LabelNameInUseCopyWithImpl<$Res>
    implements $Failure_LabelNameInUseCopyWith<$Res> {
  _$Failure_LabelNameInUseCopyWithImpl(this._self, this._then);

  final Failure_LabelNameInUse _self;
  final $Res Function(Failure_LabelNameInUse) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? name = null,Object? labelId = null,}) {
  return _then(Failure_LabelNameInUse(
name: null == name ? _self.name : name // ignore: cast_nullable_to_non_nullable
as String,labelId: null == labelId ? _self.labelId : labelId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_NoSuchDevice extends Failure {
  const Failure_NoSuchDevice({required this.deviceRowId}): super._();
  

 final  String deviceRowId;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_NoSuchDeviceCopyWith<Failure_NoSuchDevice> get copyWith => _$Failure_NoSuchDeviceCopyWithImpl<Failure_NoSuchDevice>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_NoSuchDevice&&(identical(other.deviceRowId, deviceRowId) || other.deviceRowId == deviceRowId));
}


@override
int get hashCode => Object.hash(runtimeType,deviceRowId);

@override
String toString() {
  return 'Failure.noSuchDevice(deviceRowId: $deviceRowId)';
}


}

/// @nodoc
abstract mixin class $Failure_NoSuchDeviceCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_NoSuchDeviceCopyWith(Failure_NoSuchDevice value, $Res Function(Failure_NoSuchDevice) _then) = _$Failure_NoSuchDeviceCopyWithImpl;
@useResult
$Res call({
 String deviceRowId
});




}
/// @nodoc
class _$Failure_NoSuchDeviceCopyWithImpl<$Res>
    implements $Failure_NoSuchDeviceCopyWith<$Res> {
  _$Failure_NoSuchDeviceCopyWithImpl(this._self, this._then);

  final Failure_NoSuchDevice _self;
  final $Res Function(Failure_NoSuchDevice) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? deviceRowId = null,}) {
  return _then(Failure_NoSuchDevice(
deviceRowId: null == deviceRowId ? _self.deviceRowId : deviceRowId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Failure_ThisDeviceCannotBeRevoked extends Failure {
  const Failure_ThisDeviceCannotBeRevoked(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_ThisDeviceCannotBeRevoked);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Failure.thisDeviceCannotBeRevoked()';
}


}




/// @nodoc


class Failure_OutOfRange extends Failure {
  const Failure_OutOfRange({required this.value, required this.least, required this.most}): super._();
  

 final  PlatformInt64 value;
 final  PlatformInt64 least;
 final  PlatformInt64 most;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Failure_OutOfRangeCopyWith<Failure_OutOfRange> get copyWith => _$Failure_OutOfRangeCopyWithImpl<Failure_OutOfRange>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Failure_OutOfRange&&(identical(other.value, value) || other.value == value)&&(identical(other.least, least) || other.least == least)&&(identical(other.most, most) || other.most == most));
}


@override
int get hashCode => Object.hash(runtimeType,value,least,most);

@override
String toString() {
  return 'Failure.outOfRange(value: $value, least: $least, most: $most)';
}


}

/// @nodoc
abstract mixin class $Failure_OutOfRangeCopyWith<$Res> implements $FailureCopyWith<$Res> {
  factory $Failure_OutOfRangeCopyWith(Failure_OutOfRange value, $Res Function(Failure_OutOfRange) _then) = _$Failure_OutOfRangeCopyWithImpl;
@useResult
$Res call({
 PlatformInt64 value, PlatformInt64 least, PlatformInt64 most
});




}
/// @nodoc
class _$Failure_OutOfRangeCopyWithImpl<$Res>
    implements $Failure_OutOfRangeCopyWith<$Res> {
  _$Failure_OutOfRangeCopyWithImpl(this._self, this._then);

  final Failure_OutOfRange _self;
  final $Res Function(Failure_OutOfRange) _then;

/// Create a copy of Failure
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? value = null,Object? least = null,Object? most = null,}) {
  return _then(Failure_OutOfRange(
value: null == value ? _self.value : value // ignore: cast_nullable_to_non_nullable
as PlatformInt64,least: null == least ? _self.least : least // ignore: cast_nullable_to_non_nullable
as PlatformInt64,most: null == most ? _self.most : most // ignore: cast_nullable_to_non_nullable
as PlatformInt64,
  ));
}


}

/// @nodoc
mixin _$NoteAction {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is NoteAction);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'NoteAction()';
}


}

/// @nodoc
class $NoteActionCopyWith<$Res>  {
$NoteActionCopyWith(NoteAction _, $Res Function(NoteAction) __);
}


/// Adds pattern-matching-related methods to [NoteAction].
extension NoteActionPatterns on NoteAction {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( NoteAction_SetPinned value)?  setPinned,TResult Function( NoteAction_SetArchived value)?  setArchived,TResult Function( NoteAction_SetColour value)?  setColour,TResult Function( NoteAction_AddLabel value)?  addLabel,TResult Function( NoteAction_RemoveLabel value)?  removeLabel,TResult Function( NoteAction_Trash value)?  trash,TResult Function( NoteAction_Restore value)?  restore,required TResult orElse(),}){
final _that = this;
switch (_that) {
case NoteAction_SetPinned() when setPinned != null:
return setPinned(_that);case NoteAction_SetArchived() when setArchived != null:
return setArchived(_that);case NoteAction_SetColour() when setColour != null:
return setColour(_that);case NoteAction_AddLabel() when addLabel != null:
return addLabel(_that);case NoteAction_RemoveLabel() when removeLabel != null:
return removeLabel(_that);case NoteAction_Trash() when trash != null:
return trash(_that);case NoteAction_Restore() when restore != null:
return restore(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( NoteAction_SetPinned value)  setPinned,required TResult Function( NoteAction_SetArchived value)  setArchived,required TResult Function( NoteAction_SetColour value)  setColour,required TResult Function( NoteAction_AddLabel value)  addLabel,required TResult Function( NoteAction_RemoveLabel value)  removeLabel,required TResult Function( NoteAction_Trash value)  trash,required TResult Function( NoteAction_Restore value)  restore,}){
final _that = this;
switch (_that) {
case NoteAction_SetPinned():
return setPinned(_that);case NoteAction_SetArchived():
return setArchived(_that);case NoteAction_SetColour():
return setColour(_that);case NoteAction_AddLabel():
return addLabel(_that);case NoteAction_RemoveLabel():
return removeLabel(_that);case NoteAction_Trash():
return trash(_that);case NoteAction_Restore():
return restore(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( NoteAction_SetPinned value)?  setPinned,TResult? Function( NoteAction_SetArchived value)?  setArchived,TResult? Function( NoteAction_SetColour value)?  setColour,TResult? Function( NoteAction_AddLabel value)?  addLabel,TResult? Function( NoteAction_RemoveLabel value)?  removeLabel,TResult? Function( NoteAction_Trash value)?  trash,TResult? Function( NoteAction_Restore value)?  restore,}){
final _that = this;
switch (_that) {
case NoteAction_SetPinned() when setPinned != null:
return setPinned(_that);case NoteAction_SetArchived() when setArchived != null:
return setArchived(_that);case NoteAction_SetColour() when setColour != null:
return setColour(_that);case NoteAction_AddLabel() when addLabel != null:
return addLabel(_that);case NoteAction_RemoveLabel() when removeLabel != null:
return removeLabel(_that);case NoteAction_Trash() when trash != null:
return trash(_that);case NoteAction_Restore() when restore != null:
return restore(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( bool pinned)?  setPinned,TResult Function( bool archived)?  setArchived,TResult Function( String? colour)?  setColour,TResult Function( String labelId)?  addLabel,TResult Function( String labelId)?  removeLabel,TResult Function()?  trash,TResult Function()?  restore,required TResult orElse(),}) {final _that = this;
switch (_that) {
case NoteAction_SetPinned() when setPinned != null:
return setPinned(_that.pinned);case NoteAction_SetArchived() when setArchived != null:
return setArchived(_that.archived);case NoteAction_SetColour() when setColour != null:
return setColour(_that.colour);case NoteAction_AddLabel() when addLabel != null:
return addLabel(_that.labelId);case NoteAction_RemoveLabel() when removeLabel != null:
return removeLabel(_that.labelId);case NoteAction_Trash() when trash != null:
return trash();case NoteAction_Restore() when restore != null:
return restore();case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( bool pinned)  setPinned,required TResult Function( bool archived)  setArchived,required TResult Function( String? colour)  setColour,required TResult Function( String labelId)  addLabel,required TResult Function( String labelId)  removeLabel,required TResult Function()  trash,required TResult Function()  restore,}) {final _that = this;
switch (_that) {
case NoteAction_SetPinned():
return setPinned(_that.pinned);case NoteAction_SetArchived():
return setArchived(_that.archived);case NoteAction_SetColour():
return setColour(_that.colour);case NoteAction_AddLabel():
return addLabel(_that.labelId);case NoteAction_RemoveLabel():
return removeLabel(_that.labelId);case NoteAction_Trash():
return trash();case NoteAction_Restore():
return restore();}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( bool pinned)?  setPinned,TResult? Function( bool archived)?  setArchived,TResult? Function( String? colour)?  setColour,TResult? Function( String labelId)?  addLabel,TResult? Function( String labelId)?  removeLabel,TResult? Function()?  trash,TResult? Function()?  restore,}) {final _that = this;
switch (_that) {
case NoteAction_SetPinned() when setPinned != null:
return setPinned(_that.pinned);case NoteAction_SetArchived() when setArchived != null:
return setArchived(_that.archived);case NoteAction_SetColour() when setColour != null:
return setColour(_that.colour);case NoteAction_AddLabel() when addLabel != null:
return addLabel(_that.labelId);case NoteAction_RemoveLabel() when removeLabel != null:
return removeLabel(_that.labelId);case NoteAction_Trash() when trash != null:
return trash();case NoteAction_Restore() when restore != null:
return restore();case _:
  return null;

}
}

}

/// @nodoc


class NoteAction_SetPinned extends NoteAction {
  const NoteAction_SetPinned({required this.pinned}): super._();
  

 final  bool pinned;

/// Create a copy of NoteAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NoteAction_SetPinnedCopyWith<NoteAction_SetPinned> get copyWith => _$NoteAction_SetPinnedCopyWithImpl<NoteAction_SetPinned>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is NoteAction_SetPinned&&(identical(other.pinned, pinned) || other.pinned == pinned));
}


@override
int get hashCode => Object.hash(runtimeType,pinned);

@override
String toString() {
  return 'NoteAction.setPinned(pinned: $pinned)';
}


}

/// @nodoc
abstract mixin class $NoteAction_SetPinnedCopyWith<$Res> implements $NoteActionCopyWith<$Res> {
  factory $NoteAction_SetPinnedCopyWith(NoteAction_SetPinned value, $Res Function(NoteAction_SetPinned) _then) = _$NoteAction_SetPinnedCopyWithImpl;
@useResult
$Res call({
 bool pinned
});




}
/// @nodoc
class _$NoteAction_SetPinnedCopyWithImpl<$Res>
    implements $NoteAction_SetPinnedCopyWith<$Res> {
  _$NoteAction_SetPinnedCopyWithImpl(this._self, this._then);

  final NoteAction_SetPinned _self;
  final $Res Function(NoteAction_SetPinned) _then;

/// Create a copy of NoteAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? pinned = null,}) {
  return _then(NoteAction_SetPinned(
pinned: null == pinned ? _self.pinned : pinned // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class NoteAction_SetArchived extends NoteAction {
  const NoteAction_SetArchived({required this.archived}): super._();
  

 final  bool archived;

/// Create a copy of NoteAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NoteAction_SetArchivedCopyWith<NoteAction_SetArchived> get copyWith => _$NoteAction_SetArchivedCopyWithImpl<NoteAction_SetArchived>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is NoteAction_SetArchived&&(identical(other.archived, archived) || other.archived == archived));
}


@override
int get hashCode => Object.hash(runtimeType,archived);

@override
String toString() {
  return 'NoteAction.setArchived(archived: $archived)';
}


}

/// @nodoc
abstract mixin class $NoteAction_SetArchivedCopyWith<$Res> implements $NoteActionCopyWith<$Res> {
  factory $NoteAction_SetArchivedCopyWith(NoteAction_SetArchived value, $Res Function(NoteAction_SetArchived) _then) = _$NoteAction_SetArchivedCopyWithImpl;
@useResult
$Res call({
 bool archived
});




}
/// @nodoc
class _$NoteAction_SetArchivedCopyWithImpl<$Res>
    implements $NoteAction_SetArchivedCopyWith<$Res> {
  _$NoteAction_SetArchivedCopyWithImpl(this._self, this._then);

  final NoteAction_SetArchived _self;
  final $Res Function(NoteAction_SetArchived) _then;

/// Create a copy of NoteAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? archived = null,}) {
  return _then(NoteAction_SetArchived(
archived: null == archived ? _self.archived : archived // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class NoteAction_SetColour extends NoteAction {
  const NoteAction_SetColour({this.colour}): super._();
  

 final  String? colour;

/// Create a copy of NoteAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NoteAction_SetColourCopyWith<NoteAction_SetColour> get copyWith => _$NoteAction_SetColourCopyWithImpl<NoteAction_SetColour>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is NoteAction_SetColour&&(identical(other.colour, colour) || other.colour == colour));
}


@override
int get hashCode => Object.hash(runtimeType,colour);

@override
String toString() {
  return 'NoteAction.setColour(colour: $colour)';
}


}

/// @nodoc
abstract mixin class $NoteAction_SetColourCopyWith<$Res> implements $NoteActionCopyWith<$Res> {
  factory $NoteAction_SetColourCopyWith(NoteAction_SetColour value, $Res Function(NoteAction_SetColour) _then) = _$NoteAction_SetColourCopyWithImpl;
@useResult
$Res call({
 String? colour
});




}
/// @nodoc
class _$NoteAction_SetColourCopyWithImpl<$Res>
    implements $NoteAction_SetColourCopyWith<$Res> {
  _$NoteAction_SetColourCopyWithImpl(this._self, this._then);

  final NoteAction_SetColour _self;
  final $Res Function(NoteAction_SetColour) _then;

/// Create a copy of NoteAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? colour = freezed,}) {
  return _then(NoteAction_SetColour(
colour: freezed == colour ? _self.colour : colour // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc


class NoteAction_AddLabel extends NoteAction {
  const NoteAction_AddLabel({required this.labelId}): super._();
  

 final  String labelId;

/// Create a copy of NoteAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NoteAction_AddLabelCopyWith<NoteAction_AddLabel> get copyWith => _$NoteAction_AddLabelCopyWithImpl<NoteAction_AddLabel>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is NoteAction_AddLabel&&(identical(other.labelId, labelId) || other.labelId == labelId));
}


@override
int get hashCode => Object.hash(runtimeType,labelId);

@override
String toString() {
  return 'NoteAction.addLabel(labelId: $labelId)';
}


}

/// @nodoc
abstract mixin class $NoteAction_AddLabelCopyWith<$Res> implements $NoteActionCopyWith<$Res> {
  factory $NoteAction_AddLabelCopyWith(NoteAction_AddLabel value, $Res Function(NoteAction_AddLabel) _then) = _$NoteAction_AddLabelCopyWithImpl;
@useResult
$Res call({
 String labelId
});




}
/// @nodoc
class _$NoteAction_AddLabelCopyWithImpl<$Res>
    implements $NoteAction_AddLabelCopyWith<$Res> {
  _$NoteAction_AddLabelCopyWithImpl(this._self, this._then);

  final NoteAction_AddLabel _self;
  final $Res Function(NoteAction_AddLabel) _then;

/// Create a copy of NoteAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? labelId = null,}) {
  return _then(NoteAction_AddLabel(
labelId: null == labelId ? _self.labelId : labelId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class NoteAction_RemoveLabel extends NoteAction {
  const NoteAction_RemoveLabel({required this.labelId}): super._();
  

 final  String labelId;

/// Create a copy of NoteAction
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NoteAction_RemoveLabelCopyWith<NoteAction_RemoveLabel> get copyWith => _$NoteAction_RemoveLabelCopyWithImpl<NoteAction_RemoveLabel>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is NoteAction_RemoveLabel&&(identical(other.labelId, labelId) || other.labelId == labelId));
}


@override
int get hashCode => Object.hash(runtimeType,labelId);

@override
String toString() {
  return 'NoteAction.removeLabel(labelId: $labelId)';
}


}

/// @nodoc
abstract mixin class $NoteAction_RemoveLabelCopyWith<$Res> implements $NoteActionCopyWith<$Res> {
  factory $NoteAction_RemoveLabelCopyWith(NoteAction_RemoveLabel value, $Res Function(NoteAction_RemoveLabel) _then) = _$NoteAction_RemoveLabelCopyWithImpl;
@useResult
$Res call({
 String labelId
});




}
/// @nodoc
class _$NoteAction_RemoveLabelCopyWithImpl<$Res>
    implements $NoteAction_RemoveLabelCopyWith<$Res> {
  _$NoteAction_RemoveLabelCopyWithImpl(this._self, this._then);

  final NoteAction_RemoveLabel _self;
  final $Res Function(NoteAction_RemoveLabel) _then;

/// Create a copy of NoteAction
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? labelId = null,}) {
  return _then(NoteAction_RemoveLabel(
labelId: null == labelId ? _self.labelId : labelId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class NoteAction_Trash extends NoteAction {
  const NoteAction_Trash(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is NoteAction_Trash);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'NoteAction.trash()';
}


}




/// @nodoc


class NoteAction_Restore extends NoteAction {
  const NoteAction_Restore(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is NoteAction_Restore);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'NoteAction.restore()';
}


}




/// @nodoc
mixin _$NoteColour {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is NoteColour);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'NoteColour()';
}


}

/// @nodoc
class $NoteColourCopyWith<$Res>  {
$NoteColourCopyWith(NoteColour _, $Res Function(NoteColour) __);
}


/// Adds pattern-matching-related methods to [NoteColour].
extension NoteColourPatterns on NoteColour {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( NoteColour_Swatch value)?  swatch,TResult Function( NoteColour_Shade value)?  shade,TResult Function( NoteColour_Unreadable value)?  unreadable,required TResult orElse(),}){
final _that = this;
switch (_that) {
case NoteColour_Swatch() when swatch != null:
return swatch(_that);case NoteColour_Shade() when shade != null:
return shade(_that);case NoteColour_Unreadable() when unreadable != null:
return unreadable(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( NoteColour_Swatch value)  swatch,required TResult Function( NoteColour_Shade value)  shade,required TResult Function( NoteColour_Unreadable value)  unreadable,}){
final _that = this;
switch (_that) {
case NoteColour_Swatch():
return swatch(_that);case NoteColour_Shade():
return shade(_that);case NoteColour_Unreadable():
return unreadable(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( NoteColour_Swatch value)?  swatch,TResult? Function( NoteColour_Shade value)?  shade,TResult? Function( NoteColour_Unreadable value)?  unreadable,}){
final _that = this;
switch (_that) {
case NoteColour_Swatch() when swatch != null:
return swatch(_that);case NoteColour_Shade() when shade != null:
return shade(_that);case NoteColour_Unreadable() when unreadable != null:
return unreadable(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( int index,  Fill light,  Fill dark)?  swatch,TResult Function( Fill light,  Fill dark)?  shade,TResult Function()?  unreadable,required TResult orElse(),}) {final _that = this;
switch (_that) {
case NoteColour_Swatch() when swatch != null:
return swatch(_that.index,_that.light,_that.dark);case NoteColour_Shade() when shade != null:
return shade(_that.light,_that.dark);case NoteColour_Unreadable() when unreadable != null:
return unreadable();case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( int index,  Fill light,  Fill dark)  swatch,required TResult Function( Fill light,  Fill dark)  shade,required TResult Function()  unreadable,}) {final _that = this;
switch (_that) {
case NoteColour_Swatch():
return swatch(_that.index,_that.light,_that.dark);case NoteColour_Shade():
return shade(_that.light,_that.dark);case NoteColour_Unreadable():
return unreadable();}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( int index,  Fill light,  Fill dark)?  swatch,TResult? Function( Fill light,  Fill dark)?  shade,TResult? Function()?  unreadable,}) {final _that = this;
switch (_that) {
case NoteColour_Swatch() when swatch != null:
return swatch(_that.index,_that.light,_that.dark);case NoteColour_Shade() when shade != null:
return shade(_that.light,_that.dark);case NoteColour_Unreadable() when unreadable != null:
return unreadable();case _:
  return null;

}
}

}

/// @nodoc


class NoteColour_Swatch extends NoteColour {
  const NoteColour_Swatch({required this.index, required this.light, required this.dark}): super._();
  

 final  int index;
 final  Fill light;
 final  Fill dark;

/// Create a copy of NoteColour
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NoteColour_SwatchCopyWith<NoteColour_Swatch> get copyWith => _$NoteColour_SwatchCopyWithImpl<NoteColour_Swatch>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is NoteColour_Swatch&&(identical(other.index, index) || other.index == index)&&(identical(other.light, light) || other.light == light)&&(identical(other.dark, dark) || other.dark == dark));
}


@override
int get hashCode => Object.hash(runtimeType,index,light,dark);

@override
String toString() {
  return 'NoteColour.swatch(index: $index, light: $light, dark: $dark)';
}


}

/// @nodoc
abstract mixin class $NoteColour_SwatchCopyWith<$Res> implements $NoteColourCopyWith<$Res> {
  factory $NoteColour_SwatchCopyWith(NoteColour_Swatch value, $Res Function(NoteColour_Swatch) _then) = _$NoteColour_SwatchCopyWithImpl;
@useResult
$Res call({
 int index, Fill light, Fill dark
});




}
/// @nodoc
class _$NoteColour_SwatchCopyWithImpl<$Res>
    implements $NoteColour_SwatchCopyWith<$Res> {
  _$NoteColour_SwatchCopyWithImpl(this._self, this._then);

  final NoteColour_Swatch _self;
  final $Res Function(NoteColour_Swatch) _then;

/// Create a copy of NoteColour
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? index = null,Object? light = null,Object? dark = null,}) {
  return _then(NoteColour_Swatch(
index: null == index ? _self.index : index // ignore: cast_nullable_to_non_nullable
as int,light: null == light ? _self.light : light // ignore: cast_nullable_to_non_nullable
as Fill,dark: null == dark ? _self.dark : dark // ignore: cast_nullable_to_non_nullable
as Fill,
  ));
}


}

/// @nodoc


class NoteColour_Shade extends NoteColour {
  const NoteColour_Shade({required this.light, required this.dark}): super._();
  

 final  Fill light;
 final  Fill dark;

/// Create a copy of NoteColour
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NoteColour_ShadeCopyWith<NoteColour_Shade> get copyWith => _$NoteColour_ShadeCopyWithImpl<NoteColour_Shade>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is NoteColour_Shade&&(identical(other.light, light) || other.light == light)&&(identical(other.dark, dark) || other.dark == dark));
}


@override
int get hashCode => Object.hash(runtimeType,light,dark);

@override
String toString() {
  return 'NoteColour.shade(light: $light, dark: $dark)';
}


}

/// @nodoc
abstract mixin class $NoteColour_ShadeCopyWith<$Res> implements $NoteColourCopyWith<$Res> {
  factory $NoteColour_ShadeCopyWith(NoteColour_Shade value, $Res Function(NoteColour_Shade) _then) = _$NoteColour_ShadeCopyWithImpl;
@useResult
$Res call({
 Fill light, Fill dark
});




}
/// @nodoc
class _$NoteColour_ShadeCopyWithImpl<$Res>
    implements $NoteColour_ShadeCopyWith<$Res> {
  _$NoteColour_ShadeCopyWithImpl(this._self, this._then);

  final NoteColour_Shade _self;
  final $Res Function(NoteColour_Shade) _then;

/// Create a copy of NoteColour
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? light = null,Object? dark = null,}) {
  return _then(NoteColour_Shade(
light: null == light ? _self.light : light // ignore: cast_nullable_to_non_nullable
as Fill,dark: null == dark ? _self.dark : dark // ignore: cast_nullable_to_non_nullable
as Fill,
  ));
}


}

/// @nodoc


class NoteColour_Unreadable extends NoteColour {
  const NoteColour_Unreadable(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is NoteColour_Unreadable);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'NoteColour.unreadable()';
}


}




/// @nodoc
mixin _$Operation {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Operation()';
}


}

/// @nodoc
class $OperationCopyWith<$Res>  {
$OperationCopyWith(Operation _, $Res Function(Operation) __);
}


/// Adds pattern-matching-related methods to [Operation].
extension OperationPatterns on Operation {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( Operation_InsertText value)?  insertText,TResult Function( Operation_DeleteText value)?  deleteText,TResult Function( Operation_Backspace value)?  backspace,TResult Function( Operation_DeleteForward value)?  deleteForward,TResult Function( Operation_SplitLine value)?  splitLine,TResult Function( Operation_JoinWithPrevious value)?  joinWithPrevious,TResult Function( Operation_CaretMoved value)?  caretMoved,TResult Function( Operation_ToggleMark value)?  toggleMark,TResult Function( Operation_ClearMarks value)?  clearMarks,TResult Function( Operation_SetHeading value)?  setHeading,TResult Function( Operation_ShowCheckboxes value)?  showCheckboxes,TResult Function( Operation_HideCheckboxes value)?  hideCheckboxes,TResult Function( Operation_SetChecked value)?  setChecked,TResult Function( Operation_UncheckAll value)?  uncheckAll,TResult Function( Operation_DeleteCheckedItems value)?  deleteCheckedItems,TResult Function( Operation_AppendItem value)?  appendItem,TResult Function( Operation_Indent value)?  indent,TResult Function( Operation_Outdent value)?  outdent,TResult Function( Operation_Drag value)?  drag,TResult Function( Operation_DeleteLine value)?  deleteLine,TResult Function( Operation_TitleInsert value)?  titleInsert,TResult Function( Operation_TitleDelete value)?  titleDelete,TResult Function( Operation_AttachPicture value)?  attachPicture,TResult Function( Operation_RemoveAttachment value)?  removeAttachment,required TResult orElse(),}){
final _that = this;
switch (_that) {
case Operation_InsertText() when insertText != null:
return insertText(_that);case Operation_DeleteText() when deleteText != null:
return deleteText(_that);case Operation_Backspace() when backspace != null:
return backspace(_that);case Operation_DeleteForward() when deleteForward != null:
return deleteForward(_that);case Operation_SplitLine() when splitLine != null:
return splitLine(_that);case Operation_JoinWithPrevious() when joinWithPrevious != null:
return joinWithPrevious(_that);case Operation_CaretMoved() when caretMoved != null:
return caretMoved(_that);case Operation_ToggleMark() when toggleMark != null:
return toggleMark(_that);case Operation_ClearMarks() when clearMarks != null:
return clearMarks(_that);case Operation_SetHeading() when setHeading != null:
return setHeading(_that);case Operation_ShowCheckboxes() when showCheckboxes != null:
return showCheckboxes(_that);case Operation_HideCheckboxes() when hideCheckboxes != null:
return hideCheckboxes(_that);case Operation_SetChecked() when setChecked != null:
return setChecked(_that);case Operation_UncheckAll() when uncheckAll != null:
return uncheckAll(_that);case Operation_DeleteCheckedItems() when deleteCheckedItems != null:
return deleteCheckedItems(_that);case Operation_AppendItem() when appendItem != null:
return appendItem(_that);case Operation_Indent() when indent != null:
return indent(_that);case Operation_Outdent() when outdent != null:
return outdent(_that);case Operation_Drag() when drag != null:
return drag(_that);case Operation_DeleteLine() when deleteLine != null:
return deleteLine(_that);case Operation_TitleInsert() when titleInsert != null:
return titleInsert(_that);case Operation_TitleDelete() when titleDelete != null:
return titleDelete(_that);case Operation_AttachPicture() when attachPicture != null:
return attachPicture(_that);case Operation_RemoveAttachment() when removeAttachment != null:
return removeAttachment(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( Operation_InsertText value)  insertText,required TResult Function( Operation_DeleteText value)  deleteText,required TResult Function( Operation_Backspace value)  backspace,required TResult Function( Operation_DeleteForward value)  deleteForward,required TResult Function( Operation_SplitLine value)  splitLine,required TResult Function( Operation_JoinWithPrevious value)  joinWithPrevious,required TResult Function( Operation_CaretMoved value)  caretMoved,required TResult Function( Operation_ToggleMark value)  toggleMark,required TResult Function( Operation_ClearMarks value)  clearMarks,required TResult Function( Operation_SetHeading value)  setHeading,required TResult Function( Operation_ShowCheckboxes value)  showCheckboxes,required TResult Function( Operation_HideCheckboxes value)  hideCheckboxes,required TResult Function( Operation_SetChecked value)  setChecked,required TResult Function( Operation_UncheckAll value)  uncheckAll,required TResult Function( Operation_DeleteCheckedItems value)  deleteCheckedItems,required TResult Function( Operation_AppendItem value)  appendItem,required TResult Function( Operation_Indent value)  indent,required TResult Function( Operation_Outdent value)  outdent,required TResult Function( Operation_Drag value)  drag,required TResult Function( Operation_DeleteLine value)  deleteLine,required TResult Function( Operation_TitleInsert value)  titleInsert,required TResult Function( Operation_TitleDelete value)  titleDelete,required TResult Function( Operation_AttachPicture value)  attachPicture,required TResult Function( Operation_RemoveAttachment value)  removeAttachment,}){
final _that = this;
switch (_that) {
case Operation_InsertText():
return insertText(_that);case Operation_DeleteText():
return deleteText(_that);case Operation_Backspace():
return backspace(_that);case Operation_DeleteForward():
return deleteForward(_that);case Operation_SplitLine():
return splitLine(_that);case Operation_JoinWithPrevious():
return joinWithPrevious(_that);case Operation_CaretMoved():
return caretMoved(_that);case Operation_ToggleMark():
return toggleMark(_that);case Operation_ClearMarks():
return clearMarks(_that);case Operation_SetHeading():
return setHeading(_that);case Operation_ShowCheckboxes():
return showCheckboxes(_that);case Operation_HideCheckboxes():
return hideCheckboxes(_that);case Operation_SetChecked():
return setChecked(_that);case Operation_UncheckAll():
return uncheckAll(_that);case Operation_DeleteCheckedItems():
return deleteCheckedItems(_that);case Operation_AppendItem():
return appendItem(_that);case Operation_Indent():
return indent(_that);case Operation_Outdent():
return outdent(_that);case Operation_Drag():
return drag(_that);case Operation_DeleteLine():
return deleteLine(_that);case Operation_TitleInsert():
return titleInsert(_that);case Operation_TitleDelete():
return titleDelete(_that);case Operation_AttachPicture():
return attachPicture(_that);case Operation_RemoveAttachment():
return removeAttachment(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( Operation_InsertText value)?  insertText,TResult? Function( Operation_DeleteText value)?  deleteText,TResult? Function( Operation_Backspace value)?  backspace,TResult? Function( Operation_DeleteForward value)?  deleteForward,TResult? Function( Operation_SplitLine value)?  splitLine,TResult? Function( Operation_JoinWithPrevious value)?  joinWithPrevious,TResult? Function( Operation_CaretMoved value)?  caretMoved,TResult? Function( Operation_ToggleMark value)?  toggleMark,TResult? Function( Operation_ClearMarks value)?  clearMarks,TResult? Function( Operation_SetHeading value)?  setHeading,TResult? Function( Operation_ShowCheckboxes value)?  showCheckboxes,TResult? Function( Operation_HideCheckboxes value)?  hideCheckboxes,TResult? Function( Operation_SetChecked value)?  setChecked,TResult? Function( Operation_UncheckAll value)?  uncheckAll,TResult? Function( Operation_DeleteCheckedItems value)?  deleteCheckedItems,TResult? Function( Operation_AppendItem value)?  appendItem,TResult? Function( Operation_Indent value)?  indent,TResult? Function( Operation_Outdent value)?  outdent,TResult? Function( Operation_Drag value)?  drag,TResult? Function( Operation_DeleteLine value)?  deleteLine,TResult? Function( Operation_TitleInsert value)?  titleInsert,TResult? Function( Operation_TitleDelete value)?  titleDelete,TResult? Function( Operation_AttachPicture value)?  attachPicture,TResult? Function( Operation_RemoveAttachment value)?  removeAttachment,}){
final _that = this;
switch (_that) {
case Operation_InsertText() when insertText != null:
return insertText(_that);case Operation_DeleteText() when deleteText != null:
return deleteText(_that);case Operation_Backspace() when backspace != null:
return backspace(_that);case Operation_DeleteForward() when deleteForward != null:
return deleteForward(_that);case Operation_SplitLine() when splitLine != null:
return splitLine(_that);case Operation_JoinWithPrevious() when joinWithPrevious != null:
return joinWithPrevious(_that);case Operation_CaretMoved() when caretMoved != null:
return caretMoved(_that);case Operation_ToggleMark() when toggleMark != null:
return toggleMark(_that);case Operation_ClearMarks() when clearMarks != null:
return clearMarks(_that);case Operation_SetHeading() when setHeading != null:
return setHeading(_that);case Operation_ShowCheckboxes() when showCheckboxes != null:
return showCheckboxes(_that);case Operation_HideCheckboxes() when hideCheckboxes != null:
return hideCheckboxes(_that);case Operation_SetChecked() when setChecked != null:
return setChecked(_that);case Operation_UncheckAll() when uncheckAll != null:
return uncheckAll(_that);case Operation_DeleteCheckedItems() when deleteCheckedItems != null:
return deleteCheckedItems(_that);case Operation_AppendItem() when appendItem != null:
return appendItem(_that);case Operation_Indent() when indent != null:
return indent(_that);case Operation_Outdent() when outdent != null:
return outdent(_that);case Operation_Drag() when drag != null:
return drag(_that);case Operation_DeleteLine() when deleteLine != null:
return deleteLine(_that);case Operation_TitleInsert() when titleInsert != null:
return titleInsert(_that);case Operation_TitleDelete() when titleDelete != null:
return titleDelete(_that);case Operation_AttachPicture() when attachPicture != null:
return attachPicture(_that);case Operation_RemoveAttachment() when removeAttachment != null:
return removeAttachment(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( int at,  String text)?  insertText,TResult Function( int at,  int end)?  deleteText,TResult Function( int caret)?  backspace,TResult Function( int caret)?  deleteForward,TResult Function( int at)?  splitLine,TResult Function( int line)?  joinWithPrevious,TResult Function()?  caretMoved,TResult Function( int at,  int end,  Mark mark)?  toggleMark,TResult Function( int at,  int end)?  clearMarks,TResult Function( int line,  Heading heading)?  setHeading,TResult Function()?  showCheckboxes,TResult Function( bool deleteChecked)?  hideCheckboxes,TResult Function( int line,  bool checked)?  setChecked,TResult Function()?  uncheckAll,TResult Function()?  deleteCheckedItems,TResult Function()?  appendItem,TResult Function( int line)?  indent,TResult Function( int line)?  outdent,TResult Function( int line,  int gap)?  drag,TResult Function( int line)?  deleteLine,TResult Function( int at,  String text)?  titleInsert,TResult Function( int at,  int end)?  titleDelete,TResult Function( Uint8List bytes,  int width,  int height,  String mime)?  attachPicture,TResult Function( String hash)?  removeAttachment,required TResult orElse(),}) {final _that = this;
switch (_that) {
case Operation_InsertText() when insertText != null:
return insertText(_that.at,_that.text);case Operation_DeleteText() when deleteText != null:
return deleteText(_that.at,_that.end);case Operation_Backspace() when backspace != null:
return backspace(_that.caret);case Operation_DeleteForward() when deleteForward != null:
return deleteForward(_that.caret);case Operation_SplitLine() when splitLine != null:
return splitLine(_that.at);case Operation_JoinWithPrevious() when joinWithPrevious != null:
return joinWithPrevious(_that.line);case Operation_CaretMoved() when caretMoved != null:
return caretMoved();case Operation_ToggleMark() when toggleMark != null:
return toggleMark(_that.at,_that.end,_that.mark);case Operation_ClearMarks() when clearMarks != null:
return clearMarks(_that.at,_that.end);case Operation_SetHeading() when setHeading != null:
return setHeading(_that.line,_that.heading);case Operation_ShowCheckboxes() when showCheckboxes != null:
return showCheckboxes();case Operation_HideCheckboxes() when hideCheckboxes != null:
return hideCheckboxes(_that.deleteChecked);case Operation_SetChecked() when setChecked != null:
return setChecked(_that.line,_that.checked);case Operation_UncheckAll() when uncheckAll != null:
return uncheckAll();case Operation_DeleteCheckedItems() when deleteCheckedItems != null:
return deleteCheckedItems();case Operation_AppendItem() when appendItem != null:
return appendItem();case Operation_Indent() when indent != null:
return indent(_that.line);case Operation_Outdent() when outdent != null:
return outdent(_that.line);case Operation_Drag() when drag != null:
return drag(_that.line,_that.gap);case Operation_DeleteLine() when deleteLine != null:
return deleteLine(_that.line);case Operation_TitleInsert() when titleInsert != null:
return titleInsert(_that.at,_that.text);case Operation_TitleDelete() when titleDelete != null:
return titleDelete(_that.at,_that.end);case Operation_AttachPicture() when attachPicture != null:
return attachPicture(_that.bytes,_that.width,_that.height,_that.mime);case Operation_RemoveAttachment() when removeAttachment != null:
return removeAttachment(_that.hash);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( int at,  String text)  insertText,required TResult Function( int at,  int end)  deleteText,required TResult Function( int caret)  backspace,required TResult Function( int caret)  deleteForward,required TResult Function( int at)  splitLine,required TResult Function( int line)  joinWithPrevious,required TResult Function()  caretMoved,required TResult Function( int at,  int end,  Mark mark)  toggleMark,required TResult Function( int at,  int end)  clearMarks,required TResult Function( int line,  Heading heading)  setHeading,required TResult Function()  showCheckboxes,required TResult Function( bool deleteChecked)  hideCheckboxes,required TResult Function( int line,  bool checked)  setChecked,required TResult Function()  uncheckAll,required TResult Function()  deleteCheckedItems,required TResult Function()  appendItem,required TResult Function( int line)  indent,required TResult Function( int line)  outdent,required TResult Function( int line,  int gap)  drag,required TResult Function( int line)  deleteLine,required TResult Function( int at,  String text)  titleInsert,required TResult Function( int at,  int end)  titleDelete,required TResult Function( Uint8List bytes,  int width,  int height,  String mime)  attachPicture,required TResult Function( String hash)  removeAttachment,}) {final _that = this;
switch (_that) {
case Operation_InsertText():
return insertText(_that.at,_that.text);case Operation_DeleteText():
return deleteText(_that.at,_that.end);case Operation_Backspace():
return backspace(_that.caret);case Operation_DeleteForward():
return deleteForward(_that.caret);case Operation_SplitLine():
return splitLine(_that.at);case Operation_JoinWithPrevious():
return joinWithPrevious(_that.line);case Operation_CaretMoved():
return caretMoved();case Operation_ToggleMark():
return toggleMark(_that.at,_that.end,_that.mark);case Operation_ClearMarks():
return clearMarks(_that.at,_that.end);case Operation_SetHeading():
return setHeading(_that.line,_that.heading);case Operation_ShowCheckboxes():
return showCheckboxes();case Operation_HideCheckboxes():
return hideCheckboxes(_that.deleteChecked);case Operation_SetChecked():
return setChecked(_that.line,_that.checked);case Operation_UncheckAll():
return uncheckAll();case Operation_DeleteCheckedItems():
return deleteCheckedItems();case Operation_AppendItem():
return appendItem();case Operation_Indent():
return indent(_that.line);case Operation_Outdent():
return outdent(_that.line);case Operation_Drag():
return drag(_that.line,_that.gap);case Operation_DeleteLine():
return deleteLine(_that.line);case Operation_TitleInsert():
return titleInsert(_that.at,_that.text);case Operation_TitleDelete():
return titleDelete(_that.at,_that.end);case Operation_AttachPicture():
return attachPicture(_that.bytes,_that.width,_that.height,_that.mime);case Operation_RemoveAttachment():
return removeAttachment(_that.hash);}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( int at,  String text)?  insertText,TResult? Function( int at,  int end)?  deleteText,TResult? Function( int caret)?  backspace,TResult? Function( int caret)?  deleteForward,TResult? Function( int at)?  splitLine,TResult? Function( int line)?  joinWithPrevious,TResult? Function()?  caretMoved,TResult? Function( int at,  int end,  Mark mark)?  toggleMark,TResult? Function( int at,  int end)?  clearMarks,TResult? Function( int line,  Heading heading)?  setHeading,TResult? Function()?  showCheckboxes,TResult? Function( bool deleteChecked)?  hideCheckboxes,TResult? Function( int line,  bool checked)?  setChecked,TResult? Function()?  uncheckAll,TResult? Function()?  deleteCheckedItems,TResult? Function()?  appendItem,TResult? Function( int line)?  indent,TResult? Function( int line)?  outdent,TResult? Function( int line,  int gap)?  drag,TResult? Function( int line)?  deleteLine,TResult? Function( int at,  String text)?  titleInsert,TResult? Function( int at,  int end)?  titleDelete,TResult? Function( Uint8List bytes,  int width,  int height,  String mime)?  attachPicture,TResult? Function( String hash)?  removeAttachment,}) {final _that = this;
switch (_that) {
case Operation_InsertText() when insertText != null:
return insertText(_that.at,_that.text);case Operation_DeleteText() when deleteText != null:
return deleteText(_that.at,_that.end);case Operation_Backspace() when backspace != null:
return backspace(_that.caret);case Operation_DeleteForward() when deleteForward != null:
return deleteForward(_that.caret);case Operation_SplitLine() when splitLine != null:
return splitLine(_that.at);case Operation_JoinWithPrevious() when joinWithPrevious != null:
return joinWithPrevious(_that.line);case Operation_CaretMoved() when caretMoved != null:
return caretMoved();case Operation_ToggleMark() when toggleMark != null:
return toggleMark(_that.at,_that.end,_that.mark);case Operation_ClearMarks() when clearMarks != null:
return clearMarks(_that.at,_that.end);case Operation_SetHeading() when setHeading != null:
return setHeading(_that.line,_that.heading);case Operation_ShowCheckboxes() when showCheckboxes != null:
return showCheckboxes();case Operation_HideCheckboxes() when hideCheckboxes != null:
return hideCheckboxes(_that.deleteChecked);case Operation_SetChecked() when setChecked != null:
return setChecked(_that.line,_that.checked);case Operation_UncheckAll() when uncheckAll != null:
return uncheckAll();case Operation_DeleteCheckedItems() when deleteCheckedItems != null:
return deleteCheckedItems();case Operation_AppendItem() when appendItem != null:
return appendItem();case Operation_Indent() when indent != null:
return indent(_that.line);case Operation_Outdent() when outdent != null:
return outdent(_that.line);case Operation_Drag() when drag != null:
return drag(_that.line,_that.gap);case Operation_DeleteLine() when deleteLine != null:
return deleteLine(_that.line);case Operation_TitleInsert() when titleInsert != null:
return titleInsert(_that.at,_that.text);case Operation_TitleDelete() when titleDelete != null:
return titleDelete(_that.at,_that.end);case Operation_AttachPicture() when attachPicture != null:
return attachPicture(_that.bytes,_that.width,_that.height,_that.mime);case Operation_RemoveAttachment() when removeAttachment != null:
return removeAttachment(_that.hash);case _:
  return null;

}
}

}

/// @nodoc


class Operation_InsertText extends Operation {
  const Operation_InsertText({required this.at, required this.text}): super._();
  

 final  int at;
 final  String text;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_InsertTextCopyWith<Operation_InsertText> get copyWith => _$Operation_InsertTextCopyWithImpl<Operation_InsertText>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_InsertText&&(identical(other.at, at) || other.at == at)&&(identical(other.text, text) || other.text == text));
}


@override
int get hashCode => Object.hash(runtimeType,at,text);

@override
String toString() {
  return 'Operation.insertText(at: $at, text: $text)';
}


}

/// @nodoc
abstract mixin class $Operation_InsertTextCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_InsertTextCopyWith(Operation_InsertText value, $Res Function(Operation_InsertText) _then) = _$Operation_InsertTextCopyWithImpl;
@useResult
$Res call({
 int at, String text
});




}
/// @nodoc
class _$Operation_InsertTextCopyWithImpl<$Res>
    implements $Operation_InsertTextCopyWith<$Res> {
  _$Operation_InsertTextCopyWithImpl(this._self, this._then);

  final Operation_InsertText _self;
  final $Res Function(Operation_InsertText) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? at = null,Object? text = null,}) {
  return _then(Operation_InsertText(
at: null == at ? _self.at : at // ignore: cast_nullable_to_non_nullable
as int,text: null == text ? _self.text : text // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Operation_DeleteText extends Operation {
  const Operation_DeleteText({required this.at, required this.end}): super._();
  

 final  int at;
 final  int end;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_DeleteTextCopyWith<Operation_DeleteText> get copyWith => _$Operation_DeleteTextCopyWithImpl<Operation_DeleteText>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_DeleteText&&(identical(other.at, at) || other.at == at)&&(identical(other.end, end) || other.end == end));
}


@override
int get hashCode => Object.hash(runtimeType,at,end);

@override
String toString() {
  return 'Operation.deleteText(at: $at, end: $end)';
}


}

/// @nodoc
abstract mixin class $Operation_DeleteTextCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_DeleteTextCopyWith(Operation_DeleteText value, $Res Function(Operation_DeleteText) _then) = _$Operation_DeleteTextCopyWithImpl;
@useResult
$Res call({
 int at, int end
});




}
/// @nodoc
class _$Operation_DeleteTextCopyWithImpl<$Res>
    implements $Operation_DeleteTextCopyWith<$Res> {
  _$Operation_DeleteTextCopyWithImpl(this._self, this._then);

  final Operation_DeleteText _self;
  final $Res Function(Operation_DeleteText) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? at = null,Object? end = null,}) {
  return _then(Operation_DeleteText(
at: null == at ? _self.at : at // ignore: cast_nullable_to_non_nullable
as int,end: null == end ? _self.end : end // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Operation_Backspace extends Operation {
  const Operation_Backspace({required this.caret}): super._();
  

 final  int caret;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_BackspaceCopyWith<Operation_Backspace> get copyWith => _$Operation_BackspaceCopyWithImpl<Operation_Backspace>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_Backspace&&(identical(other.caret, caret) || other.caret == caret));
}


@override
int get hashCode => Object.hash(runtimeType,caret);

@override
String toString() {
  return 'Operation.backspace(caret: $caret)';
}


}

/// @nodoc
abstract mixin class $Operation_BackspaceCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_BackspaceCopyWith(Operation_Backspace value, $Res Function(Operation_Backspace) _then) = _$Operation_BackspaceCopyWithImpl;
@useResult
$Res call({
 int caret
});




}
/// @nodoc
class _$Operation_BackspaceCopyWithImpl<$Res>
    implements $Operation_BackspaceCopyWith<$Res> {
  _$Operation_BackspaceCopyWithImpl(this._self, this._then);

  final Operation_Backspace _self;
  final $Res Function(Operation_Backspace) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? caret = null,}) {
  return _then(Operation_Backspace(
caret: null == caret ? _self.caret : caret // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Operation_DeleteForward extends Operation {
  const Operation_DeleteForward({required this.caret}): super._();
  

 final  int caret;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_DeleteForwardCopyWith<Operation_DeleteForward> get copyWith => _$Operation_DeleteForwardCopyWithImpl<Operation_DeleteForward>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_DeleteForward&&(identical(other.caret, caret) || other.caret == caret));
}


@override
int get hashCode => Object.hash(runtimeType,caret);

@override
String toString() {
  return 'Operation.deleteForward(caret: $caret)';
}


}

/// @nodoc
abstract mixin class $Operation_DeleteForwardCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_DeleteForwardCopyWith(Operation_DeleteForward value, $Res Function(Operation_DeleteForward) _then) = _$Operation_DeleteForwardCopyWithImpl;
@useResult
$Res call({
 int caret
});




}
/// @nodoc
class _$Operation_DeleteForwardCopyWithImpl<$Res>
    implements $Operation_DeleteForwardCopyWith<$Res> {
  _$Operation_DeleteForwardCopyWithImpl(this._self, this._then);

  final Operation_DeleteForward _self;
  final $Res Function(Operation_DeleteForward) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? caret = null,}) {
  return _then(Operation_DeleteForward(
caret: null == caret ? _self.caret : caret // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Operation_SplitLine extends Operation {
  const Operation_SplitLine({required this.at}): super._();
  

 final  int at;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_SplitLineCopyWith<Operation_SplitLine> get copyWith => _$Operation_SplitLineCopyWithImpl<Operation_SplitLine>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_SplitLine&&(identical(other.at, at) || other.at == at));
}


@override
int get hashCode => Object.hash(runtimeType,at);

@override
String toString() {
  return 'Operation.splitLine(at: $at)';
}


}

/// @nodoc
abstract mixin class $Operation_SplitLineCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_SplitLineCopyWith(Operation_SplitLine value, $Res Function(Operation_SplitLine) _then) = _$Operation_SplitLineCopyWithImpl;
@useResult
$Res call({
 int at
});




}
/// @nodoc
class _$Operation_SplitLineCopyWithImpl<$Res>
    implements $Operation_SplitLineCopyWith<$Res> {
  _$Operation_SplitLineCopyWithImpl(this._self, this._then);

  final Operation_SplitLine _self;
  final $Res Function(Operation_SplitLine) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? at = null,}) {
  return _then(Operation_SplitLine(
at: null == at ? _self.at : at // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Operation_JoinWithPrevious extends Operation {
  const Operation_JoinWithPrevious({required this.line}): super._();
  

 final  int line;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_JoinWithPreviousCopyWith<Operation_JoinWithPrevious> get copyWith => _$Operation_JoinWithPreviousCopyWithImpl<Operation_JoinWithPrevious>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_JoinWithPrevious&&(identical(other.line, line) || other.line == line));
}


@override
int get hashCode => Object.hash(runtimeType,line);

@override
String toString() {
  return 'Operation.joinWithPrevious(line: $line)';
}


}

/// @nodoc
abstract mixin class $Operation_JoinWithPreviousCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_JoinWithPreviousCopyWith(Operation_JoinWithPrevious value, $Res Function(Operation_JoinWithPrevious) _then) = _$Operation_JoinWithPreviousCopyWithImpl;
@useResult
$Res call({
 int line
});




}
/// @nodoc
class _$Operation_JoinWithPreviousCopyWithImpl<$Res>
    implements $Operation_JoinWithPreviousCopyWith<$Res> {
  _$Operation_JoinWithPreviousCopyWithImpl(this._self, this._then);

  final Operation_JoinWithPrevious _self;
  final $Res Function(Operation_JoinWithPrevious) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? line = null,}) {
  return _then(Operation_JoinWithPrevious(
line: null == line ? _self.line : line // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Operation_CaretMoved extends Operation {
  const Operation_CaretMoved(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_CaretMoved);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Operation.caretMoved()';
}


}




/// @nodoc


class Operation_ToggleMark extends Operation {
  const Operation_ToggleMark({required this.at, required this.end, required this.mark}): super._();
  

 final  int at;
 final  int end;
 final  Mark mark;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_ToggleMarkCopyWith<Operation_ToggleMark> get copyWith => _$Operation_ToggleMarkCopyWithImpl<Operation_ToggleMark>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_ToggleMark&&(identical(other.at, at) || other.at == at)&&(identical(other.end, end) || other.end == end)&&(identical(other.mark, mark) || other.mark == mark));
}


@override
int get hashCode => Object.hash(runtimeType,at,end,mark);

@override
String toString() {
  return 'Operation.toggleMark(at: $at, end: $end, mark: $mark)';
}


}

/// @nodoc
abstract mixin class $Operation_ToggleMarkCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_ToggleMarkCopyWith(Operation_ToggleMark value, $Res Function(Operation_ToggleMark) _then) = _$Operation_ToggleMarkCopyWithImpl;
@useResult
$Res call({
 int at, int end, Mark mark
});




}
/// @nodoc
class _$Operation_ToggleMarkCopyWithImpl<$Res>
    implements $Operation_ToggleMarkCopyWith<$Res> {
  _$Operation_ToggleMarkCopyWithImpl(this._self, this._then);

  final Operation_ToggleMark _self;
  final $Res Function(Operation_ToggleMark) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? at = null,Object? end = null,Object? mark = null,}) {
  return _then(Operation_ToggleMark(
at: null == at ? _self.at : at // ignore: cast_nullable_to_non_nullable
as int,end: null == end ? _self.end : end // ignore: cast_nullable_to_non_nullable
as int,mark: null == mark ? _self.mark : mark // ignore: cast_nullable_to_non_nullable
as Mark,
  ));
}


}

/// @nodoc


class Operation_ClearMarks extends Operation {
  const Operation_ClearMarks({required this.at, required this.end}): super._();
  

 final  int at;
 final  int end;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_ClearMarksCopyWith<Operation_ClearMarks> get copyWith => _$Operation_ClearMarksCopyWithImpl<Operation_ClearMarks>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_ClearMarks&&(identical(other.at, at) || other.at == at)&&(identical(other.end, end) || other.end == end));
}


@override
int get hashCode => Object.hash(runtimeType,at,end);

@override
String toString() {
  return 'Operation.clearMarks(at: $at, end: $end)';
}


}

/// @nodoc
abstract mixin class $Operation_ClearMarksCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_ClearMarksCopyWith(Operation_ClearMarks value, $Res Function(Operation_ClearMarks) _then) = _$Operation_ClearMarksCopyWithImpl;
@useResult
$Res call({
 int at, int end
});




}
/// @nodoc
class _$Operation_ClearMarksCopyWithImpl<$Res>
    implements $Operation_ClearMarksCopyWith<$Res> {
  _$Operation_ClearMarksCopyWithImpl(this._self, this._then);

  final Operation_ClearMarks _self;
  final $Res Function(Operation_ClearMarks) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? at = null,Object? end = null,}) {
  return _then(Operation_ClearMarks(
at: null == at ? _self.at : at // ignore: cast_nullable_to_non_nullable
as int,end: null == end ? _self.end : end // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Operation_SetHeading extends Operation {
  const Operation_SetHeading({required this.line, required this.heading}): super._();
  

 final  int line;
 final  Heading heading;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_SetHeadingCopyWith<Operation_SetHeading> get copyWith => _$Operation_SetHeadingCopyWithImpl<Operation_SetHeading>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_SetHeading&&(identical(other.line, line) || other.line == line)&&(identical(other.heading, heading) || other.heading == heading));
}


@override
int get hashCode => Object.hash(runtimeType,line,heading);

@override
String toString() {
  return 'Operation.setHeading(line: $line, heading: $heading)';
}


}

/// @nodoc
abstract mixin class $Operation_SetHeadingCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_SetHeadingCopyWith(Operation_SetHeading value, $Res Function(Operation_SetHeading) _then) = _$Operation_SetHeadingCopyWithImpl;
@useResult
$Res call({
 int line, Heading heading
});




}
/// @nodoc
class _$Operation_SetHeadingCopyWithImpl<$Res>
    implements $Operation_SetHeadingCopyWith<$Res> {
  _$Operation_SetHeadingCopyWithImpl(this._self, this._then);

  final Operation_SetHeading _self;
  final $Res Function(Operation_SetHeading) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? line = null,Object? heading = null,}) {
  return _then(Operation_SetHeading(
line: null == line ? _self.line : line // ignore: cast_nullable_to_non_nullable
as int,heading: null == heading ? _self.heading : heading // ignore: cast_nullable_to_non_nullable
as Heading,
  ));
}


}

/// @nodoc


class Operation_ShowCheckboxes extends Operation {
  const Operation_ShowCheckboxes(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_ShowCheckboxes);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Operation.showCheckboxes()';
}


}




/// @nodoc


class Operation_HideCheckboxes extends Operation {
  const Operation_HideCheckboxes({required this.deleteChecked}): super._();
  

 final  bool deleteChecked;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_HideCheckboxesCopyWith<Operation_HideCheckboxes> get copyWith => _$Operation_HideCheckboxesCopyWithImpl<Operation_HideCheckboxes>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_HideCheckboxes&&(identical(other.deleteChecked, deleteChecked) || other.deleteChecked == deleteChecked));
}


@override
int get hashCode => Object.hash(runtimeType,deleteChecked);

@override
String toString() {
  return 'Operation.hideCheckboxes(deleteChecked: $deleteChecked)';
}


}

/// @nodoc
abstract mixin class $Operation_HideCheckboxesCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_HideCheckboxesCopyWith(Operation_HideCheckboxes value, $Res Function(Operation_HideCheckboxes) _then) = _$Operation_HideCheckboxesCopyWithImpl;
@useResult
$Res call({
 bool deleteChecked
});




}
/// @nodoc
class _$Operation_HideCheckboxesCopyWithImpl<$Res>
    implements $Operation_HideCheckboxesCopyWith<$Res> {
  _$Operation_HideCheckboxesCopyWithImpl(this._self, this._then);

  final Operation_HideCheckboxes _self;
  final $Res Function(Operation_HideCheckboxes) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? deleteChecked = null,}) {
  return _then(Operation_HideCheckboxes(
deleteChecked: null == deleteChecked ? _self.deleteChecked : deleteChecked // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Operation_SetChecked extends Operation {
  const Operation_SetChecked({required this.line, required this.checked}): super._();
  

 final  int line;
 final  bool checked;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_SetCheckedCopyWith<Operation_SetChecked> get copyWith => _$Operation_SetCheckedCopyWithImpl<Operation_SetChecked>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_SetChecked&&(identical(other.line, line) || other.line == line)&&(identical(other.checked, checked) || other.checked == checked));
}


@override
int get hashCode => Object.hash(runtimeType,line,checked);

@override
String toString() {
  return 'Operation.setChecked(line: $line, checked: $checked)';
}


}

/// @nodoc
abstract mixin class $Operation_SetCheckedCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_SetCheckedCopyWith(Operation_SetChecked value, $Res Function(Operation_SetChecked) _then) = _$Operation_SetCheckedCopyWithImpl;
@useResult
$Res call({
 int line, bool checked
});




}
/// @nodoc
class _$Operation_SetCheckedCopyWithImpl<$Res>
    implements $Operation_SetCheckedCopyWith<$Res> {
  _$Operation_SetCheckedCopyWithImpl(this._self, this._then);

  final Operation_SetChecked _self;
  final $Res Function(Operation_SetChecked) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? line = null,Object? checked = null,}) {
  return _then(Operation_SetChecked(
line: null == line ? _self.line : line // ignore: cast_nullable_to_non_nullable
as int,checked: null == checked ? _self.checked : checked // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Operation_UncheckAll extends Operation {
  const Operation_UncheckAll(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_UncheckAll);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Operation.uncheckAll()';
}


}




/// @nodoc


class Operation_DeleteCheckedItems extends Operation {
  const Operation_DeleteCheckedItems(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_DeleteCheckedItems);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Operation.deleteCheckedItems()';
}


}




/// @nodoc


class Operation_AppendItem extends Operation {
  const Operation_AppendItem(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_AppendItem);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Operation.appendItem()';
}


}




/// @nodoc


class Operation_Indent extends Operation {
  const Operation_Indent({required this.line}): super._();
  

 final  int line;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_IndentCopyWith<Operation_Indent> get copyWith => _$Operation_IndentCopyWithImpl<Operation_Indent>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_Indent&&(identical(other.line, line) || other.line == line));
}


@override
int get hashCode => Object.hash(runtimeType,line);

@override
String toString() {
  return 'Operation.indent(line: $line)';
}


}

/// @nodoc
abstract mixin class $Operation_IndentCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_IndentCopyWith(Operation_Indent value, $Res Function(Operation_Indent) _then) = _$Operation_IndentCopyWithImpl;
@useResult
$Res call({
 int line
});




}
/// @nodoc
class _$Operation_IndentCopyWithImpl<$Res>
    implements $Operation_IndentCopyWith<$Res> {
  _$Operation_IndentCopyWithImpl(this._self, this._then);

  final Operation_Indent _self;
  final $Res Function(Operation_Indent) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? line = null,}) {
  return _then(Operation_Indent(
line: null == line ? _self.line : line // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Operation_Outdent extends Operation {
  const Operation_Outdent({required this.line}): super._();
  

 final  int line;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_OutdentCopyWith<Operation_Outdent> get copyWith => _$Operation_OutdentCopyWithImpl<Operation_Outdent>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_Outdent&&(identical(other.line, line) || other.line == line));
}


@override
int get hashCode => Object.hash(runtimeType,line);

@override
String toString() {
  return 'Operation.outdent(line: $line)';
}


}

/// @nodoc
abstract mixin class $Operation_OutdentCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_OutdentCopyWith(Operation_Outdent value, $Res Function(Operation_Outdent) _then) = _$Operation_OutdentCopyWithImpl;
@useResult
$Res call({
 int line
});




}
/// @nodoc
class _$Operation_OutdentCopyWithImpl<$Res>
    implements $Operation_OutdentCopyWith<$Res> {
  _$Operation_OutdentCopyWithImpl(this._self, this._then);

  final Operation_Outdent _self;
  final $Res Function(Operation_Outdent) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? line = null,}) {
  return _then(Operation_Outdent(
line: null == line ? _self.line : line // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Operation_Drag extends Operation {
  const Operation_Drag({required this.line, required this.gap}): super._();
  

 final  int line;
 final  int gap;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_DragCopyWith<Operation_Drag> get copyWith => _$Operation_DragCopyWithImpl<Operation_Drag>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_Drag&&(identical(other.line, line) || other.line == line)&&(identical(other.gap, gap) || other.gap == gap));
}


@override
int get hashCode => Object.hash(runtimeType,line,gap);

@override
String toString() {
  return 'Operation.drag(line: $line, gap: $gap)';
}


}

/// @nodoc
abstract mixin class $Operation_DragCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_DragCopyWith(Operation_Drag value, $Res Function(Operation_Drag) _then) = _$Operation_DragCopyWithImpl;
@useResult
$Res call({
 int line, int gap
});




}
/// @nodoc
class _$Operation_DragCopyWithImpl<$Res>
    implements $Operation_DragCopyWith<$Res> {
  _$Operation_DragCopyWithImpl(this._self, this._then);

  final Operation_Drag _self;
  final $Res Function(Operation_Drag) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? line = null,Object? gap = null,}) {
  return _then(Operation_Drag(
line: null == line ? _self.line : line // ignore: cast_nullable_to_non_nullable
as int,gap: null == gap ? _self.gap : gap // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Operation_DeleteLine extends Operation {
  const Operation_DeleteLine({required this.line}): super._();
  

 final  int line;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_DeleteLineCopyWith<Operation_DeleteLine> get copyWith => _$Operation_DeleteLineCopyWithImpl<Operation_DeleteLine>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_DeleteLine&&(identical(other.line, line) || other.line == line));
}


@override
int get hashCode => Object.hash(runtimeType,line);

@override
String toString() {
  return 'Operation.deleteLine(line: $line)';
}


}

/// @nodoc
abstract mixin class $Operation_DeleteLineCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_DeleteLineCopyWith(Operation_DeleteLine value, $Res Function(Operation_DeleteLine) _then) = _$Operation_DeleteLineCopyWithImpl;
@useResult
$Res call({
 int line
});




}
/// @nodoc
class _$Operation_DeleteLineCopyWithImpl<$Res>
    implements $Operation_DeleteLineCopyWith<$Res> {
  _$Operation_DeleteLineCopyWithImpl(this._self, this._then);

  final Operation_DeleteLine _self;
  final $Res Function(Operation_DeleteLine) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? line = null,}) {
  return _then(Operation_DeleteLine(
line: null == line ? _self.line : line // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Operation_TitleInsert extends Operation {
  const Operation_TitleInsert({required this.at, required this.text}): super._();
  

 final  int at;
 final  String text;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_TitleInsertCopyWith<Operation_TitleInsert> get copyWith => _$Operation_TitleInsertCopyWithImpl<Operation_TitleInsert>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_TitleInsert&&(identical(other.at, at) || other.at == at)&&(identical(other.text, text) || other.text == text));
}


@override
int get hashCode => Object.hash(runtimeType,at,text);

@override
String toString() {
  return 'Operation.titleInsert(at: $at, text: $text)';
}


}

/// @nodoc
abstract mixin class $Operation_TitleInsertCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_TitleInsertCopyWith(Operation_TitleInsert value, $Res Function(Operation_TitleInsert) _then) = _$Operation_TitleInsertCopyWithImpl;
@useResult
$Res call({
 int at, String text
});




}
/// @nodoc
class _$Operation_TitleInsertCopyWithImpl<$Res>
    implements $Operation_TitleInsertCopyWith<$Res> {
  _$Operation_TitleInsertCopyWithImpl(this._self, this._then);

  final Operation_TitleInsert _self;
  final $Res Function(Operation_TitleInsert) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? at = null,Object? text = null,}) {
  return _then(Operation_TitleInsert(
at: null == at ? _self.at : at // ignore: cast_nullable_to_non_nullable
as int,text: null == text ? _self.text : text // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Operation_TitleDelete extends Operation {
  const Operation_TitleDelete({required this.at, required this.end}): super._();
  

 final  int at;
 final  int end;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_TitleDeleteCopyWith<Operation_TitleDelete> get copyWith => _$Operation_TitleDeleteCopyWithImpl<Operation_TitleDelete>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_TitleDelete&&(identical(other.at, at) || other.at == at)&&(identical(other.end, end) || other.end == end));
}


@override
int get hashCode => Object.hash(runtimeType,at,end);

@override
String toString() {
  return 'Operation.titleDelete(at: $at, end: $end)';
}


}

/// @nodoc
abstract mixin class $Operation_TitleDeleteCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_TitleDeleteCopyWith(Operation_TitleDelete value, $Res Function(Operation_TitleDelete) _then) = _$Operation_TitleDeleteCopyWithImpl;
@useResult
$Res call({
 int at, int end
});




}
/// @nodoc
class _$Operation_TitleDeleteCopyWithImpl<$Res>
    implements $Operation_TitleDeleteCopyWith<$Res> {
  _$Operation_TitleDeleteCopyWithImpl(this._self, this._then);

  final Operation_TitleDelete _self;
  final $Res Function(Operation_TitleDelete) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? at = null,Object? end = null,}) {
  return _then(Operation_TitleDelete(
at: null == at ? _self.at : at // ignore: cast_nullable_to_non_nullable
as int,end: null == end ? _self.end : end // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Operation_AttachPicture extends Operation {
  const Operation_AttachPicture({required this.bytes, required this.width, required this.height, required this.mime}): super._();
  

 final  Uint8List bytes;
 final  int width;
 final  int height;
 final  String mime;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_AttachPictureCopyWith<Operation_AttachPicture> get copyWith => _$Operation_AttachPictureCopyWithImpl<Operation_AttachPicture>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_AttachPicture&&const DeepCollectionEquality().equals(other.bytes, bytes)&&(identical(other.width, width) || other.width == width)&&(identical(other.height, height) || other.height == height)&&(identical(other.mime, mime) || other.mime == mime));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(bytes),width,height,mime);

@override
String toString() {
  return 'Operation.attachPicture(bytes: $bytes, width: $width, height: $height, mime: $mime)';
}


}

/// @nodoc
abstract mixin class $Operation_AttachPictureCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_AttachPictureCopyWith(Operation_AttachPicture value, $Res Function(Operation_AttachPicture) _then) = _$Operation_AttachPictureCopyWithImpl;
@useResult
$Res call({
 Uint8List bytes, int width, int height, String mime
});




}
/// @nodoc
class _$Operation_AttachPictureCopyWithImpl<$Res>
    implements $Operation_AttachPictureCopyWith<$Res> {
  _$Operation_AttachPictureCopyWithImpl(this._self, this._then);

  final Operation_AttachPicture _self;
  final $Res Function(Operation_AttachPicture) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? bytes = null,Object? width = null,Object? height = null,Object? mime = null,}) {
  return _then(Operation_AttachPicture(
bytes: null == bytes ? _self.bytes : bytes // ignore: cast_nullable_to_non_nullable
as Uint8List,width: null == width ? _self.width : width // ignore: cast_nullable_to_non_nullable
as int,height: null == height ? _self.height : height // ignore: cast_nullable_to_non_nullable
as int,mime: null == mime ? _self.mime : mime // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Operation_RemoveAttachment extends Operation {
  const Operation_RemoveAttachment({required this.hash}): super._();
  

 final  String hash;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Operation_RemoveAttachmentCopyWith<Operation_RemoveAttachment> get copyWith => _$Operation_RemoveAttachmentCopyWithImpl<Operation_RemoveAttachment>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Operation_RemoveAttachment&&(identical(other.hash, hash) || other.hash == hash));
}


@override
int get hashCode => Object.hash(runtimeType,hash);

@override
String toString() {
  return 'Operation.removeAttachment(hash: $hash)';
}


}

/// @nodoc
abstract mixin class $Operation_RemoveAttachmentCopyWith<$Res> implements $OperationCopyWith<$Res> {
  factory $Operation_RemoveAttachmentCopyWith(Operation_RemoveAttachment value, $Res Function(Operation_RemoveAttachment) _then) = _$Operation_RemoveAttachmentCopyWithImpl;
@useResult
$Res call({
 String hash
});




}
/// @nodoc
class _$Operation_RemoveAttachmentCopyWithImpl<$Res>
    implements $Operation_RemoveAttachmentCopyWith<$Res> {
  _$Operation_RemoveAttachmentCopyWithImpl(this._self, this._then);

  final Operation_RemoveAttachment _self;
  final $Res Function(Operation_RemoveAttachment) _then;

/// Create a copy of Operation
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? hash = null,}) {
  return _then(Operation_RemoveAttachment(
hash: null == hash ? _self.hash : hash // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc
mixin _$Origin {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Origin);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Origin()';
}


}

/// @nodoc
class $OriginCopyWith<$Res>  {
$OriginCopyWith(Origin _, $Res Function(Origin) __);
}


/// Adds pattern-matching-related methods to [Origin].
extension OriginPatterns on Origin {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( Origin_Local value)?  local,TResult Function( Origin_Remote value)?  remote,required TResult orElse(),}){
final _that = this;
switch (_that) {
case Origin_Local() when local != null:
return local(_that);case Origin_Remote() when remote != null:
return remote(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( Origin_Local value)  local,required TResult Function( Origin_Remote value)  remote,}){
final _that = this;
switch (_that) {
case Origin_Local():
return local(_that);case Origin_Remote():
return remote(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( Origin_Local value)?  local,TResult? Function( Origin_Remote value)?  remote,}){
final _that = this;
switch (_that) {
case Origin_Local() when local != null:
return local(_that);case Origin_Remote() when remote != null:
return remote(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( int commandId)?  local,TResult Function()?  remote,required TResult orElse(),}) {final _that = this;
switch (_that) {
case Origin_Local() when local != null:
return local(_that.commandId);case Origin_Remote() when remote != null:
return remote();case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( int commandId)  local,required TResult Function()  remote,}) {final _that = this;
switch (_that) {
case Origin_Local():
return local(_that.commandId);case Origin_Remote():
return remote();}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( int commandId)?  local,TResult? Function()?  remote,}) {final _that = this;
switch (_that) {
case Origin_Local() when local != null:
return local(_that.commandId);case Origin_Remote() when remote != null:
return remote();case _:
  return null;

}
}

}

/// @nodoc


class Origin_Local extends Origin {
  const Origin_Local({required this.commandId}): super._();
  

 final  int commandId;

/// Create a copy of Origin
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Origin_LocalCopyWith<Origin_Local> get copyWith => _$Origin_LocalCopyWithImpl<Origin_Local>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Origin_Local&&(identical(other.commandId, commandId) || other.commandId == commandId));
}


@override
int get hashCode => Object.hash(runtimeType,commandId);

@override
String toString() {
  return 'Origin.local(commandId: $commandId)';
}


}

/// @nodoc
abstract mixin class $Origin_LocalCopyWith<$Res> implements $OriginCopyWith<$Res> {
  factory $Origin_LocalCopyWith(Origin_Local value, $Res Function(Origin_Local) _then) = _$Origin_LocalCopyWithImpl;
@useResult
$Res call({
 int commandId
});




}
/// @nodoc
class _$Origin_LocalCopyWithImpl<$Res>
    implements $Origin_LocalCopyWith<$Res> {
  _$Origin_LocalCopyWithImpl(this._self, this._then);

  final Origin_Local _self;
  final $Res Function(Origin_Local) _then;

/// Create a copy of Origin
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? commandId = null,}) {
  return _then(Origin_Local(
commandId: null == commandId ? _self.commandId : commandId // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Origin_Remote extends Origin {
  const Origin_Remote(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Origin_Remote);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Origin.remote()';
}


}




/// @nodoc
mixin _$PassEnded {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is PassEnded);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'PassEnded()';
}


}

/// @nodoc
class $PassEndedCopyWith<$Res>  {
$PassEndedCopyWith(PassEnded _, $Res Function(PassEnded) __);
}


/// Adds pattern-matching-related methods to [PassEnded].
extension PassEndedPatterns on PassEnded {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( PassEnded_Record value)?  record,TResult Function( PassEnded_Transfer value)?  transfer,TResult Function( PassEnded_Refused value)?  refused,TResult Function( PassEnded_Cancelled value)?  cancelled,required TResult orElse(),}){
final _that = this;
switch (_that) {
case PassEnded_Record() when record != null:
return record(_that);case PassEnded_Transfer() when transfer != null:
return transfer(_that);case PassEnded_Refused() when refused != null:
return refused(_that);case PassEnded_Cancelled() when cancelled != null:
return cancelled(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( PassEnded_Record value)  record,required TResult Function( PassEnded_Transfer value)  transfer,required TResult Function( PassEnded_Refused value)  refused,required TResult Function( PassEnded_Cancelled value)  cancelled,}){
final _that = this;
switch (_that) {
case PassEnded_Record():
return record(_that);case PassEnded_Transfer():
return transfer(_that);case PassEnded_Refused():
return refused(_that);case PassEnded_Cancelled():
return cancelled(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( PassEnded_Record value)?  record,TResult? Function( PassEnded_Transfer value)?  transfer,TResult? Function( PassEnded_Refused value)?  refused,TResult? Function( PassEnded_Cancelled value)?  cancelled,}){
final _that = this;
switch (_that) {
case PassEnded_Record() when record != null:
return record(_that);case PassEnded_Transfer() when transfer != null:
return transfer(_that);case PassEnded_Refused() when refused != null:
return refused(_that);case PassEnded_Cancelled() when cancelled != null:
return cancelled(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( PassOutcome outcome)?  record,TResult Function( Transfer transfer)?  transfer,TResult Function( Failure failure)?  refused,TResult Function()?  cancelled,required TResult orElse(),}) {final _that = this;
switch (_that) {
case PassEnded_Record() when record != null:
return record(_that.outcome);case PassEnded_Transfer() when transfer != null:
return transfer(_that.transfer);case PassEnded_Refused() when refused != null:
return refused(_that.failure);case PassEnded_Cancelled() when cancelled != null:
return cancelled();case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( PassOutcome outcome)  record,required TResult Function( Transfer transfer)  transfer,required TResult Function( Failure failure)  refused,required TResult Function()  cancelled,}) {final _that = this;
switch (_that) {
case PassEnded_Record():
return record(_that.outcome);case PassEnded_Transfer():
return transfer(_that.transfer);case PassEnded_Refused():
return refused(_that.failure);case PassEnded_Cancelled():
return cancelled();}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( PassOutcome outcome)?  record,TResult? Function( Transfer transfer)?  transfer,TResult? Function( Failure failure)?  refused,TResult? Function()?  cancelled,}) {final _that = this;
switch (_that) {
case PassEnded_Record() when record != null:
return record(_that.outcome);case PassEnded_Transfer() when transfer != null:
return transfer(_that.transfer);case PassEnded_Refused() when refused != null:
return refused(_that.failure);case PassEnded_Cancelled() when cancelled != null:
return cancelled();case _:
  return null;

}
}

}

/// @nodoc


class PassEnded_Record extends PassEnded {
  const PassEnded_Record({required this.outcome}): super._();
  

 final  PassOutcome outcome;

/// Create a copy of PassEnded
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$PassEnded_RecordCopyWith<PassEnded_Record> get copyWith => _$PassEnded_RecordCopyWithImpl<PassEnded_Record>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is PassEnded_Record&&(identical(other.outcome, outcome) || other.outcome == outcome));
}


@override
int get hashCode => Object.hash(runtimeType,outcome);

@override
String toString() {
  return 'PassEnded.record(outcome: $outcome)';
}


}

/// @nodoc
abstract mixin class $PassEnded_RecordCopyWith<$Res> implements $PassEndedCopyWith<$Res> {
  factory $PassEnded_RecordCopyWith(PassEnded_Record value, $Res Function(PassEnded_Record) _then) = _$PassEnded_RecordCopyWithImpl;
@useResult
$Res call({
 PassOutcome outcome
});


$PassOutcomeCopyWith<$Res> get outcome;

}
/// @nodoc
class _$PassEnded_RecordCopyWithImpl<$Res>
    implements $PassEnded_RecordCopyWith<$Res> {
  _$PassEnded_RecordCopyWithImpl(this._self, this._then);

  final PassEnded_Record _self;
  final $Res Function(PassEnded_Record) _then;

/// Create a copy of PassEnded
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? outcome = null,}) {
  return _then(PassEnded_Record(
outcome: null == outcome ? _self.outcome : outcome // ignore: cast_nullable_to_non_nullable
as PassOutcome,
  ));
}

/// Create a copy of PassEnded
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$PassOutcomeCopyWith<$Res> get outcome {
  
  return $PassOutcomeCopyWith<$Res>(_self.outcome, (value) {
    return _then(_self.copyWith(outcome: value));
  });
}
}

/// @nodoc


class PassEnded_Transfer extends PassEnded {
  const PassEnded_Transfer({required this.transfer}): super._();
  

 final  Transfer transfer;

/// Create a copy of PassEnded
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$PassEnded_TransferCopyWith<PassEnded_Transfer> get copyWith => _$PassEnded_TransferCopyWithImpl<PassEnded_Transfer>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is PassEnded_Transfer&&(identical(other.transfer, transfer) || other.transfer == transfer));
}


@override
int get hashCode => Object.hash(runtimeType,transfer);

@override
String toString() {
  return 'PassEnded.transfer(transfer: $transfer)';
}


}

/// @nodoc
abstract mixin class $PassEnded_TransferCopyWith<$Res> implements $PassEndedCopyWith<$Res> {
  factory $PassEnded_TransferCopyWith(PassEnded_Transfer value, $Res Function(PassEnded_Transfer) _then) = _$PassEnded_TransferCopyWithImpl;
@useResult
$Res call({
 Transfer transfer
});




}
/// @nodoc
class _$PassEnded_TransferCopyWithImpl<$Res>
    implements $PassEnded_TransferCopyWith<$Res> {
  _$PassEnded_TransferCopyWithImpl(this._self, this._then);

  final PassEnded_Transfer _self;
  final $Res Function(PassEnded_Transfer) _then;

/// Create a copy of PassEnded
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? transfer = null,}) {
  return _then(PassEnded_Transfer(
transfer: null == transfer ? _self.transfer : transfer // ignore: cast_nullable_to_non_nullable
as Transfer,
  ));
}


}

/// @nodoc


class PassEnded_Refused extends PassEnded {
  const PassEnded_Refused({required this.failure}): super._();
  

 final  Failure failure;

/// Create a copy of PassEnded
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$PassEnded_RefusedCopyWith<PassEnded_Refused> get copyWith => _$PassEnded_RefusedCopyWithImpl<PassEnded_Refused>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is PassEnded_Refused&&(identical(other.failure, failure) || other.failure == failure));
}


@override
int get hashCode => Object.hash(runtimeType,failure);

@override
String toString() {
  return 'PassEnded.refused(failure: $failure)';
}


}

/// @nodoc
abstract mixin class $PassEnded_RefusedCopyWith<$Res> implements $PassEndedCopyWith<$Res> {
  factory $PassEnded_RefusedCopyWith(PassEnded_Refused value, $Res Function(PassEnded_Refused) _then) = _$PassEnded_RefusedCopyWithImpl;
@useResult
$Res call({
 Failure failure
});


$FailureCopyWith<$Res> get failure;

}
/// @nodoc
class _$PassEnded_RefusedCopyWithImpl<$Res>
    implements $PassEnded_RefusedCopyWith<$Res> {
  _$PassEnded_RefusedCopyWithImpl(this._self, this._then);

  final PassEnded_Refused _self;
  final $Res Function(PassEnded_Refused) _then;

/// Create a copy of PassEnded
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? failure = null,}) {
  return _then(PassEnded_Refused(
failure: null == failure ? _self.failure : failure // ignore: cast_nullable_to_non_nullable
as Failure,
  ));
}

/// Create a copy of PassEnded
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$FailureCopyWith<$Res> get failure {
  
  return $FailureCopyWith<$Res>(_self.failure, (value) {
    return _then(_self.copyWith(failure: value));
  });
}
}

/// @nodoc


class PassEnded_Cancelled extends PassEnded {
  const PassEnded_Cancelled(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is PassEnded_Cancelled);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'PassEnded.cancelled()';
}


}




/// @nodoc
mixin _$PassOutcome {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is PassOutcome);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'PassOutcome()';
}


}

/// @nodoc
class $PassOutcomeCopyWith<$Res>  {
$PassOutcomeCopyWith(PassOutcome _, $Res Function(PassOutcome) __);
}


/// Adds pattern-matching-related methods to [PassOutcome].
extension PassOutcomePatterns on PassOutcome {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( PassOutcome_Completed value)?  completed,TResult Function( PassOutcome_Unreachable value)?  unreachable,TResult Function( PassOutcome_ServerUnavailable value)?  serverUnavailable,TResult Function( PassOutcome_UpgradeRequired value)?  upgradeRequired,TResult Function( PassOutcome_SignedOut value)?  signedOut,required TResult orElse(),}){
final _that = this;
switch (_that) {
case PassOutcome_Completed() when completed != null:
return completed(_that);case PassOutcome_Unreachable() when unreachable != null:
return unreachable(_that);case PassOutcome_ServerUnavailable() when serverUnavailable != null:
return serverUnavailable(_that);case PassOutcome_UpgradeRequired() when upgradeRequired != null:
return upgradeRequired(_that);case PassOutcome_SignedOut() when signedOut != null:
return signedOut(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( PassOutcome_Completed value)  completed,required TResult Function( PassOutcome_Unreachable value)  unreachable,required TResult Function( PassOutcome_ServerUnavailable value)  serverUnavailable,required TResult Function( PassOutcome_UpgradeRequired value)  upgradeRequired,required TResult Function( PassOutcome_SignedOut value)  signedOut,}){
final _that = this;
switch (_that) {
case PassOutcome_Completed():
return completed(_that);case PassOutcome_Unreachable():
return unreachable(_that);case PassOutcome_ServerUnavailable():
return serverUnavailable(_that);case PassOutcome_UpgradeRequired():
return upgradeRequired(_that);case PassOutcome_SignedOut():
return signedOut(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( PassOutcome_Completed value)?  completed,TResult? Function( PassOutcome_Unreachable value)?  unreachable,TResult? Function( PassOutcome_ServerUnavailable value)?  serverUnavailable,TResult? Function( PassOutcome_UpgradeRequired value)?  upgradeRequired,TResult? Function( PassOutcome_SignedOut value)?  signedOut,}){
final _that = this;
switch (_that) {
case PassOutcome_Completed() when completed != null:
return completed(_that);case PassOutcome_Unreachable() when unreachable != null:
return unreachable(_that);case PassOutcome_ServerUnavailable() when serverUnavailable != null:
return serverUnavailable(_that);case PassOutcome_UpgradeRequired() when upgradeRequired != null:
return upgradeRequired(_that);case PassOutcome_SignedOut() when signedOut != null:
return signedOut(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  completed,TResult Function()?  unreachable,TResult Function( int status)?  serverUnavailable,TResult Function()?  upgradeRequired,TResult Function()?  signedOut,required TResult orElse(),}) {final _that = this;
switch (_that) {
case PassOutcome_Completed() when completed != null:
return completed();case PassOutcome_Unreachable() when unreachable != null:
return unreachable();case PassOutcome_ServerUnavailable() when serverUnavailable != null:
return serverUnavailable(_that.status);case PassOutcome_UpgradeRequired() when upgradeRequired != null:
return upgradeRequired();case PassOutcome_SignedOut() when signedOut != null:
return signedOut();case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  completed,required TResult Function()  unreachable,required TResult Function( int status)  serverUnavailable,required TResult Function()  upgradeRequired,required TResult Function()  signedOut,}) {final _that = this;
switch (_that) {
case PassOutcome_Completed():
return completed();case PassOutcome_Unreachable():
return unreachable();case PassOutcome_ServerUnavailable():
return serverUnavailable(_that.status);case PassOutcome_UpgradeRequired():
return upgradeRequired();case PassOutcome_SignedOut():
return signedOut();}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  completed,TResult? Function()?  unreachable,TResult? Function( int status)?  serverUnavailable,TResult? Function()?  upgradeRequired,TResult? Function()?  signedOut,}) {final _that = this;
switch (_that) {
case PassOutcome_Completed() when completed != null:
return completed();case PassOutcome_Unreachable() when unreachable != null:
return unreachable();case PassOutcome_ServerUnavailable() when serverUnavailable != null:
return serverUnavailable(_that.status);case PassOutcome_UpgradeRequired() when upgradeRequired != null:
return upgradeRequired();case PassOutcome_SignedOut() when signedOut != null:
return signedOut();case _:
  return null;

}
}

}

/// @nodoc


class PassOutcome_Completed extends PassOutcome {
  const PassOutcome_Completed(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is PassOutcome_Completed);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'PassOutcome.completed()';
}


}




/// @nodoc


class PassOutcome_Unreachable extends PassOutcome {
  const PassOutcome_Unreachable(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is PassOutcome_Unreachable);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'PassOutcome.unreachable()';
}


}




/// @nodoc


class PassOutcome_ServerUnavailable extends PassOutcome {
  const PassOutcome_ServerUnavailable({required this.status}): super._();
  

 final  int status;

/// Create a copy of PassOutcome
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$PassOutcome_ServerUnavailableCopyWith<PassOutcome_ServerUnavailable> get copyWith => _$PassOutcome_ServerUnavailableCopyWithImpl<PassOutcome_ServerUnavailable>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is PassOutcome_ServerUnavailable&&(identical(other.status, status) || other.status == status));
}


@override
int get hashCode => Object.hash(runtimeType,status);

@override
String toString() {
  return 'PassOutcome.serverUnavailable(status: $status)';
}


}

/// @nodoc
abstract mixin class $PassOutcome_ServerUnavailableCopyWith<$Res> implements $PassOutcomeCopyWith<$Res> {
  factory $PassOutcome_ServerUnavailableCopyWith(PassOutcome_ServerUnavailable value, $Res Function(PassOutcome_ServerUnavailable) _then) = _$PassOutcome_ServerUnavailableCopyWithImpl;
@useResult
$Res call({
 int status
});




}
/// @nodoc
class _$PassOutcome_ServerUnavailableCopyWithImpl<$Res>
    implements $PassOutcome_ServerUnavailableCopyWith<$Res> {
  _$PassOutcome_ServerUnavailableCopyWithImpl(this._self, this._then);

  final PassOutcome_ServerUnavailable _self;
  final $Res Function(PassOutcome_ServerUnavailable) _then;

/// Create a copy of PassOutcome
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? status = null,}) {
  return _then(PassOutcome_ServerUnavailable(
status: null == status ? _self.status : status // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class PassOutcome_UpgradeRequired extends PassOutcome {
  const PassOutcome_UpgradeRequired(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is PassOutcome_UpgradeRequired);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'PassOutcome.upgradeRequired()';
}


}




/// @nodoc


class PassOutcome_SignedOut extends PassOutcome {
  const PassOutcome_SignedOut(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is PassOutcome_SignedOut);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'PassOutcome.signedOut()';
}


}




/// @nodoc
mixin _$Phase {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Phase);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Phase()';
}


}

/// @nodoc
class $PhaseCopyWith<$Res>  {
$PhaseCopyWith(Phase _, $Res Function(Phase) __);
}


/// Adds pattern-matching-related methods to [Phase].
extension PhasePatterns on Phase {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( Phase_NoAccount value)?  noAccount,TResult Function( Phase_Enrolled value)?  enrolled,TResult Function( Phase_Open value)?  open,required TResult orElse(),}){
final _that = this;
switch (_that) {
case Phase_NoAccount() when noAccount != null:
return noAccount(_that);case Phase_Enrolled() when enrolled != null:
return enrolled(_that);case Phase_Open() when open != null:
return open(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( Phase_NoAccount value)  noAccount,required TResult Function( Phase_Enrolled value)  enrolled,required TResult Function( Phase_Open value)  open,}){
final _that = this;
switch (_that) {
case Phase_NoAccount():
return noAccount(_that);case Phase_Enrolled():
return enrolled(_that);case Phase_Open():
return open(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( Phase_NoAccount value)?  noAccount,TResult? Function( Phase_Enrolled value)?  enrolled,TResult? Function( Phase_Open value)?  open,}){
final _that = this;
switch (_that) {
case Phase_NoAccount() when noAccount != null:
return noAccount(_that);case Phase_Enrolled() when enrolled != null:
return enrolled(_that);case Phase_Open() when open != null:
return open(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( NoAccountCause? cause)?  noAccount,TResult Function()?  enrolled,TResult Function()?  open,required TResult orElse(),}) {final _that = this;
switch (_that) {
case Phase_NoAccount() when noAccount != null:
return noAccount(_that.cause);case Phase_Enrolled() when enrolled != null:
return enrolled();case Phase_Open() when open != null:
return open();case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( NoAccountCause? cause)  noAccount,required TResult Function()  enrolled,required TResult Function()  open,}) {final _that = this;
switch (_that) {
case Phase_NoAccount():
return noAccount(_that.cause);case Phase_Enrolled():
return enrolled();case Phase_Open():
return open();}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( NoAccountCause? cause)?  noAccount,TResult? Function()?  enrolled,TResult? Function()?  open,}) {final _that = this;
switch (_that) {
case Phase_NoAccount() when noAccount != null:
return noAccount(_that.cause);case Phase_Enrolled() when enrolled != null:
return enrolled();case Phase_Open() when open != null:
return open();case _:
  return null;

}
}

}

/// @nodoc


class Phase_NoAccount extends Phase {
  const Phase_NoAccount({this.cause}): super._();
  

 final  NoAccountCause? cause;

/// Create a copy of Phase
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Phase_NoAccountCopyWith<Phase_NoAccount> get copyWith => _$Phase_NoAccountCopyWithImpl<Phase_NoAccount>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Phase_NoAccount&&(identical(other.cause, cause) || other.cause == cause));
}


@override
int get hashCode => Object.hash(runtimeType,cause);

@override
String toString() {
  return 'Phase.noAccount(cause: $cause)';
}


}

/// @nodoc
abstract mixin class $Phase_NoAccountCopyWith<$Res> implements $PhaseCopyWith<$Res> {
  factory $Phase_NoAccountCopyWith(Phase_NoAccount value, $Res Function(Phase_NoAccount) _then) = _$Phase_NoAccountCopyWithImpl;
@useResult
$Res call({
 NoAccountCause? cause
});




}
/// @nodoc
class _$Phase_NoAccountCopyWithImpl<$Res>
    implements $Phase_NoAccountCopyWith<$Res> {
  _$Phase_NoAccountCopyWithImpl(this._self, this._then);

  final Phase_NoAccount _self;
  final $Res Function(Phase_NoAccount) _then;

/// Create a copy of Phase
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? cause = freezed,}) {
  return _then(Phase_NoAccount(
cause: freezed == cause ? _self.cause : cause // ignore: cast_nullable_to_non_nullable
as NoAccountCause?,
  ));
}


}

/// @nodoc


class Phase_Enrolled extends Phase {
  const Phase_Enrolled(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Phase_Enrolled);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Phase.enrolled()';
}


}




/// @nodoc


class Phase_Open extends Phase {
  const Phase_Open(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Phase_Open);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Phase.open()';
}


}




/// @nodoc
mixin _$Reply {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Reply()';
}


}

/// @nodoc
class $ReplyCopyWith<$Res>  {
$ReplyCopyWith(Reply _, $Res Function(Reply) __);
}


/// Adds pattern-matching-related methods to [Reply].
extension ReplyPatterns on Reply {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( Reply_Started value)?  started,TResult Function( Reply_ViewOpened value)?  viewOpened,TResult Function( Reply_ViewClosed value)?  viewClosed,TResult Function( Reply_Counted value)?  counted,TResult Function( Reply_Window value)?  window,TResult Function( Reply_NoteCreated value)?  noteCreated,TResult Function( Reply_ActedOnNotes value)?  actedOnNotes,TResult Function( Reply_Done value)?  done,TResult Function( Reply_Accepted value)?  accepted,TResult Function( Reply_PassFinished value)?  passFinished,TResult Function( Reply_TrashWindow value)?  trashWindow,TResult Function( Reply_Refused value)?  refused,TResult Function( Reply_NoteRead value)?  noteRead,TResult Function( Reply_Edited value)?  edited,TResult Function( Reply_CaretHeld value)?  caretHeld,TResult Function( Reply_CaretAt value)?  caretAt,TResult Function( Reply_MarksOn value)?  marksOn,TResult Function( Reply_Bytes value)?  bytes,TResult Function( Reply_Phase value)?  phase,TResult Function( Reply_ServerDescribed value)?  serverDescribed,TResult Function( Reply_AddressVerdict value)?  addressVerdict,TResult Function( Reply_AccountCreated value)?  accountCreated,TResult Function( Reply_Enrolled value)?  enrolled,TResult Function( Reply_Opened value)?  opened,TResult Function( Reply_Passphrase value)?  passphrase,TResult Function( Reply_KeysRestored value)?  keysRestored,TResult Function( Reply_RecoveryKit value)?  recoveryKit,TResult Function( Reply_ApiKeys value)?  apiKeys,TResult Function( Reply_ApiKeyMinted value)?  apiKeyMinted,TResult Function( Reply_Status value)?  status,TResult Function( Reply_Schedule value)?  schedule,TResult Function( Reply_HeldRows value)?  heldRows,TResult Function( Reply_Notices value)?  notices,TResult Function( Reply_Settings value)?  settings,TResult Function( Reply_Labels value)?  labels,TResult Function( Reply_LabelsCarried value)?  labelsCarried,TResult Function( Reply_LabelCreated value)?  labelCreated,TResult Function( Reply_Devices value)?  devices,required TResult orElse(),}){
final _that = this;
switch (_that) {
case Reply_Started() when started != null:
return started(_that);case Reply_ViewOpened() when viewOpened != null:
return viewOpened(_that);case Reply_ViewClosed() when viewClosed != null:
return viewClosed(_that);case Reply_Counted() when counted != null:
return counted(_that);case Reply_Window() when window != null:
return window(_that);case Reply_NoteCreated() when noteCreated != null:
return noteCreated(_that);case Reply_ActedOnNotes() when actedOnNotes != null:
return actedOnNotes(_that);case Reply_Done() when done != null:
return done(_that);case Reply_Accepted() when accepted != null:
return accepted(_that);case Reply_PassFinished() when passFinished != null:
return passFinished(_that);case Reply_TrashWindow() when trashWindow != null:
return trashWindow(_that);case Reply_Refused() when refused != null:
return refused(_that);case Reply_NoteRead() when noteRead != null:
return noteRead(_that);case Reply_Edited() when edited != null:
return edited(_that);case Reply_CaretHeld() when caretHeld != null:
return caretHeld(_that);case Reply_CaretAt() when caretAt != null:
return caretAt(_that);case Reply_MarksOn() when marksOn != null:
return marksOn(_that);case Reply_Bytes() when bytes != null:
return bytes(_that);case Reply_Phase() when phase != null:
return phase(_that);case Reply_ServerDescribed() when serverDescribed != null:
return serverDescribed(_that);case Reply_AddressVerdict() when addressVerdict != null:
return addressVerdict(_that);case Reply_AccountCreated() when accountCreated != null:
return accountCreated(_that);case Reply_Enrolled() when enrolled != null:
return enrolled(_that);case Reply_Opened() when opened != null:
return opened(_that);case Reply_Passphrase() when passphrase != null:
return passphrase(_that);case Reply_KeysRestored() when keysRestored != null:
return keysRestored(_that);case Reply_RecoveryKit() when recoveryKit != null:
return recoveryKit(_that);case Reply_ApiKeys() when apiKeys != null:
return apiKeys(_that);case Reply_ApiKeyMinted() when apiKeyMinted != null:
return apiKeyMinted(_that);case Reply_Status() when status != null:
return status(_that);case Reply_Schedule() when schedule != null:
return schedule(_that);case Reply_HeldRows() when heldRows != null:
return heldRows(_that);case Reply_Notices() when notices != null:
return notices(_that);case Reply_Settings() when settings != null:
return settings(_that);case Reply_Labels() when labels != null:
return labels(_that);case Reply_LabelsCarried() when labelsCarried != null:
return labelsCarried(_that);case Reply_LabelCreated() when labelCreated != null:
return labelCreated(_that);case Reply_Devices() when devices != null:
return devices(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( Reply_Started value)  started,required TResult Function( Reply_ViewOpened value)  viewOpened,required TResult Function( Reply_ViewClosed value)  viewClosed,required TResult Function( Reply_Counted value)  counted,required TResult Function( Reply_Window value)  window,required TResult Function( Reply_NoteCreated value)  noteCreated,required TResult Function( Reply_ActedOnNotes value)  actedOnNotes,required TResult Function( Reply_Done value)  done,required TResult Function( Reply_Accepted value)  accepted,required TResult Function( Reply_PassFinished value)  passFinished,required TResult Function( Reply_TrashWindow value)  trashWindow,required TResult Function( Reply_Refused value)  refused,required TResult Function( Reply_NoteRead value)  noteRead,required TResult Function( Reply_Edited value)  edited,required TResult Function( Reply_CaretHeld value)  caretHeld,required TResult Function( Reply_CaretAt value)  caretAt,required TResult Function( Reply_MarksOn value)  marksOn,required TResult Function( Reply_Bytes value)  bytes,required TResult Function( Reply_Phase value)  phase,required TResult Function( Reply_ServerDescribed value)  serverDescribed,required TResult Function( Reply_AddressVerdict value)  addressVerdict,required TResult Function( Reply_AccountCreated value)  accountCreated,required TResult Function( Reply_Enrolled value)  enrolled,required TResult Function( Reply_Opened value)  opened,required TResult Function( Reply_Passphrase value)  passphrase,required TResult Function( Reply_KeysRestored value)  keysRestored,required TResult Function( Reply_RecoveryKit value)  recoveryKit,required TResult Function( Reply_ApiKeys value)  apiKeys,required TResult Function( Reply_ApiKeyMinted value)  apiKeyMinted,required TResult Function( Reply_Status value)  status,required TResult Function( Reply_Schedule value)  schedule,required TResult Function( Reply_HeldRows value)  heldRows,required TResult Function( Reply_Notices value)  notices,required TResult Function( Reply_Settings value)  settings,required TResult Function( Reply_Labels value)  labels,required TResult Function( Reply_LabelsCarried value)  labelsCarried,required TResult Function( Reply_LabelCreated value)  labelCreated,required TResult Function( Reply_Devices value)  devices,}){
final _that = this;
switch (_that) {
case Reply_Started():
return started(_that);case Reply_ViewOpened():
return viewOpened(_that);case Reply_ViewClosed():
return viewClosed(_that);case Reply_Counted():
return counted(_that);case Reply_Window():
return window(_that);case Reply_NoteCreated():
return noteCreated(_that);case Reply_ActedOnNotes():
return actedOnNotes(_that);case Reply_Done():
return done(_that);case Reply_Accepted():
return accepted(_that);case Reply_PassFinished():
return passFinished(_that);case Reply_TrashWindow():
return trashWindow(_that);case Reply_Refused():
return refused(_that);case Reply_NoteRead():
return noteRead(_that);case Reply_Edited():
return edited(_that);case Reply_CaretHeld():
return caretHeld(_that);case Reply_CaretAt():
return caretAt(_that);case Reply_MarksOn():
return marksOn(_that);case Reply_Bytes():
return bytes(_that);case Reply_Phase():
return phase(_that);case Reply_ServerDescribed():
return serverDescribed(_that);case Reply_AddressVerdict():
return addressVerdict(_that);case Reply_AccountCreated():
return accountCreated(_that);case Reply_Enrolled():
return enrolled(_that);case Reply_Opened():
return opened(_that);case Reply_Passphrase():
return passphrase(_that);case Reply_KeysRestored():
return keysRestored(_that);case Reply_RecoveryKit():
return recoveryKit(_that);case Reply_ApiKeys():
return apiKeys(_that);case Reply_ApiKeyMinted():
return apiKeyMinted(_that);case Reply_Status():
return status(_that);case Reply_Schedule():
return schedule(_that);case Reply_HeldRows():
return heldRows(_that);case Reply_Notices():
return notices(_that);case Reply_Settings():
return settings(_that);case Reply_Labels():
return labels(_that);case Reply_LabelsCarried():
return labelsCarried(_that);case Reply_LabelCreated():
return labelCreated(_that);case Reply_Devices():
return devices(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( Reply_Started value)?  started,TResult? Function( Reply_ViewOpened value)?  viewOpened,TResult? Function( Reply_ViewClosed value)?  viewClosed,TResult? Function( Reply_Counted value)?  counted,TResult? Function( Reply_Window value)?  window,TResult? Function( Reply_NoteCreated value)?  noteCreated,TResult? Function( Reply_ActedOnNotes value)?  actedOnNotes,TResult? Function( Reply_Done value)?  done,TResult? Function( Reply_Accepted value)?  accepted,TResult? Function( Reply_PassFinished value)?  passFinished,TResult? Function( Reply_TrashWindow value)?  trashWindow,TResult? Function( Reply_Refused value)?  refused,TResult? Function( Reply_NoteRead value)?  noteRead,TResult? Function( Reply_Edited value)?  edited,TResult? Function( Reply_CaretHeld value)?  caretHeld,TResult? Function( Reply_CaretAt value)?  caretAt,TResult? Function( Reply_MarksOn value)?  marksOn,TResult? Function( Reply_Bytes value)?  bytes,TResult? Function( Reply_Phase value)?  phase,TResult? Function( Reply_ServerDescribed value)?  serverDescribed,TResult? Function( Reply_AddressVerdict value)?  addressVerdict,TResult? Function( Reply_AccountCreated value)?  accountCreated,TResult? Function( Reply_Enrolled value)?  enrolled,TResult? Function( Reply_Opened value)?  opened,TResult? Function( Reply_Passphrase value)?  passphrase,TResult? Function( Reply_KeysRestored value)?  keysRestored,TResult? Function( Reply_RecoveryKit value)?  recoveryKit,TResult? Function( Reply_ApiKeys value)?  apiKeys,TResult? Function( Reply_ApiKeyMinted value)?  apiKeyMinted,TResult? Function( Reply_Status value)?  status,TResult? Function( Reply_Schedule value)?  schedule,TResult? Function( Reply_HeldRows value)?  heldRows,TResult? Function( Reply_Notices value)?  notices,TResult? Function( Reply_Settings value)?  settings,TResult? Function( Reply_Labels value)?  labels,TResult? Function( Reply_LabelsCarried value)?  labelsCarried,TResult? Function( Reply_LabelCreated value)?  labelCreated,TResult? Function( Reply_Devices value)?  devices,}){
final _that = this;
switch (_that) {
case Reply_Started() when started != null:
return started(_that);case Reply_ViewOpened() when viewOpened != null:
return viewOpened(_that);case Reply_ViewClosed() when viewClosed != null:
return viewClosed(_that);case Reply_Counted() when counted != null:
return counted(_that);case Reply_Window() when window != null:
return window(_that);case Reply_NoteCreated() when noteCreated != null:
return noteCreated(_that);case Reply_ActedOnNotes() when actedOnNotes != null:
return actedOnNotes(_that);case Reply_Done() when done != null:
return done(_that);case Reply_Accepted() when accepted != null:
return accepted(_that);case Reply_PassFinished() when passFinished != null:
return passFinished(_that);case Reply_TrashWindow() when trashWindow != null:
return trashWindow(_that);case Reply_Refused() when refused != null:
return refused(_that);case Reply_NoteRead() when noteRead != null:
return noteRead(_that);case Reply_Edited() when edited != null:
return edited(_that);case Reply_CaretHeld() when caretHeld != null:
return caretHeld(_that);case Reply_CaretAt() when caretAt != null:
return caretAt(_that);case Reply_MarksOn() when marksOn != null:
return marksOn(_that);case Reply_Bytes() when bytes != null:
return bytes(_that);case Reply_Phase() when phase != null:
return phase(_that);case Reply_ServerDescribed() when serverDescribed != null:
return serverDescribed(_that);case Reply_AddressVerdict() when addressVerdict != null:
return addressVerdict(_that);case Reply_AccountCreated() when accountCreated != null:
return accountCreated(_that);case Reply_Enrolled() when enrolled != null:
return enrolled(_that);case Reply_Opened() when opened != null:
return opened(_that);case Reply_Passphrase() when passphrase != null:
return passphrase(_that);case Reply_KeysRestored() when keysRestored != null:
return keysRestored(_that);case Reply_RecoveryKit() when recoveryKit != null:
return recoveryKit(_that);case Reply_ApiKeys() when apiKeys != null:
return apiKeys(_that);case Reply_ApiKeyMinted() when apiKeyMinted != null:
return apiKeyMinted(_that);case Reply_Status() when status != null:
return status(_that);case Reply_Schedule() when schedule != null:
return schedule(_that);case Reply_HeldRows() when heldRows != null:
return heldRows(_that);case Reply_Notices() when notices != null:
return notices(_that);case Reply_Settings() when settings != null:
return settings(_that);case Reply_Labels() when labels != null:
return labels(_that);case Reply_LabelsCarried() when labelsCarried != null:
return labelsCarried(_that);case Reply_LabelCreated() when labelCreated != null:
return labelCreated(_that);case Reply_Devices() when devices != null:
return devices(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  started,TResult Function( String viewId)?  viewOpened,TResult Function()?  viewClosed,TResult Function( int count,  int pinnedCount,  int archivedCount)?  counted,TResult Function( List<Card> cards)?  window,TResult Function( String noteId)?  noteCreated,TResult Function( List<String> applied,  List<NoteRefusal> refused)?  actedOnNotes,TResult Function()?  done,TResult Function()?  accepted,TResult Function( PassOutcome outcome)?  passFinished,TResult Function( int days)?  trashWindow,TResult Function( Failure failure)?  refused,TResult Function( Note note)?  noteRead,TResult Function( bool changed,  bool automatic,  int? caret,  int? anchorId,  bool canUndo,  bool canRedo)?  edited,TResult Function( int anchorId)?  caretHeld,TResult Function( int at)?  caretAt,TResult Function( bool bold,  bool italic,  bool underline)?  marksOn,TResult Function( Uint8List bytes)?  bytes,TResult Function( Phase phase)?  phase,TResult Function( ServerDescription server)?  serverDescribed,TResult Function( AddressVerdict verdict,  String? completedAddress)?  addressVerdict,TResult Function( String accountId,  SecretString apiKey)?  accountCreated,TResult Function( String accountId,  String deviceId)?  enrolled,TResult Function( PassOutcome bootstrap)?  opened,TResult Function( bool set_)?  passphrase,TResult Function( bool alreadyRestored)?  keysRestored,TResult Function( String serverUrl,  SecretString apiKey,  SecretString recoveryCode)?  recoveryKit,TResult Function( List<ApiKey> keys)?  apiKeys,TResult Function( String keyId,  SecretString apiKey)?  apiKeyMinted,TResult Function( Status status)?  status,TResult Function( Schedule schedule)?  schedule,TResult Function( List<HeldRow> held,  List<QuarantinedRow> quarantined)?  heldRows,TResult Function( List<Notice> notices)?  notices,TResult Function( Settings settings)?  settings,TResult Function( List<Label> labels)?  labels,TResult Function( List<CarriedLabel> labels)?  labelsCarried,TResult Function( String labelId)?  labelCreated,TResult Function( List<Device> devices)?  devices,required TResult orElse(),}) {final _that = this;
switch (_that) {
case Reply_Started() when started != null:
return started();case Reply_ViewOpened() when viewOpened != null:
return viewOpened(_that.viewId);case Reply_ViewClosed() when viewClosed != null:
return viewClosed();case Reply_Counted() when counted != null:
return counted(_that.count,_that.pinnedCount,_that.archivedCount);case Reply_Window() when window != null:
return window(_that.cards);case Reply_NoteCreated() when noteCreated != null:
return noteCreated(_that.noteId);case Reply_ActedOnNotes() when actedOnNotes != null:
return actedOnNotes(_that.applied,_that.refused);case Reply_Done() when done != null:
return done();case Reply_Accepted() when accepted != null:
return accepted();case Reply_PassFinished() when passFinished != null:
return passFinished(_that.outcome);case Reply_TrashWindow() when trashWindow != null:
return trashWindow(_that.days);case Reply_Refused() when refused != null:
return refused(_that.failure);case Reply_NoteRead() when noteRead != null:
return noteRead(_that.note);case Reply_Edited() when edited != null:
return edited(_that.changed,_that.automatic,_that.caret,_that.anchorId,_that.canUndo,_that.canRedo);case Reply_CaretHeld() when caretHeld != null:
return caretHeld(_that.anchorId);case Reply_CaretAt() when caretAt != null:
return caretAt(_that.at);case Reply_MarksOn() when marksOn != null:
return marksOn(_that.bold,_that.italic,_that.underline);case Reply_Bytes() when bytes != null:
return bytes(_that.bytes);case Reply_Phase() when phase != null:
return phase(_that.phase);case Reply_ServerDescribed() when serverDescribed != null:
return serverDescribed(_that.server);case Reply_AddressVerdict() when addressVerdict != null:
return addressVerdict(_that.verdict,_that.completedAddress);case Reply_AccountCreated() when accountCreated != null:
return accountCreated(_that.accountId,_that.apiKey);case Reply_Enrolled() when enrolled != null:
return enrolled(_that.accountId,_that.deviceId);case Reply_Opened() when opened != null:
return opened(_that.bootstrap);case Reply_Passphrase() when passphrase != null:
return passphrase(_that.set_);case Reply_KeysRestored() when keysRestored != null:
return keysRestored(_that.alreadyRestored);case Reply_RecoveryKit() when recoveryKit != null:
return recoveryKit(_that.serverUrl,_that.apiKey,_that.recoveryCode);case Reply_ApiKeys() when apiKeys != null:
return apiKeys(_that.keys);case Reply_ApiKeyMinted() when apiKeyMinted != null:
return apiKeyMinted(_that.keyId,_that.apiKey);case Reply_Status() when status != null:
return status(_that.status);case Reply_Schedule() when schedule != null:
return schedule(_that.schedule);case Reply_HeldRows() when heldRows != null:
return heldRows(_that.held,_that.quarantined);case Reply_Notices() when notices != null:
return notices(_that.notices);case Reply_Settings() when settings != null:
return settings(_that.settings);case Reply_Labels() when labels != null:
return labels(_that.labels);case Reply_LabelsCarried() when labelsCarried != null:
return labelsCarried(_that.labels);case Reply_LabelCreated() when labelCreated != null:
return labelCreated(_that.labelId);case Reply_Devices() when devices != null:
return devices(_that.devices);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  started,required TResult Function( String viewId)  viewOpened,required TResult Function()  viewClosed,required TResult Function( int count,  int pinnedCount,  int archivedCount)  counted,required TResult Function( List<Card> cards)  window,required TResult Function( String noteId)  noteCreated,required TResult Function( List<String> applied,  List<NoteRefusal> refused)  actedOnNotes,required TResult Function()  done,required TResult Function()  accepted,required TResult Function( PassOutcome outcome)  passFinished,required TResult Function( int days)  trashWindow,required TResult Function( Failure failure)  refused,required TResult Function( Note note)  noteRead,required TResult Function( bool changed,  bool automatic,  int? caret,  int? anchorId,  bool canUndo,  bool canRedo)  edited,required TResult Function( int anchorId)  caretHeld,required TResult Function( int at)  caretAt,required TResult Function( bool bold,  bool italic,  bool underline)  marksOn,required TResult Function( Uint8List bytes)  bytes,required TResult Function( Phase phase)  phase,required TResult Function( ServerDescription server)  serverDescribed,required TResult Function( AddressVerdict verdict,  String? completedAddress)  addressVerdict,required TResult Function( String accountId,  SecretString apiKey)  accountCreated,required TResult Function( String accountId,  String deviceId)  enrolled,required TResult Function( PassOutcome bootstrap)  opened,required TResult Function( bool set_)  passphrase,required TResult Function( bool alreadyRestored)  keysRestored,required TResult Function( String serverUrl,  SecretString apiKey,  SecretString recoveryCode)  recoveryKit,required TResult Function( List<ApiKey> keys)  apiKeys,required TResult Function( String keyId,  SecretString apiKey)  apiKeyMinted,required TResult Function( Status status)  status,required TResult Function( Schedule schedule)  schedule,required TResult Function( List<HeldRow> held,  List<QuarantinedRow> quarantined)  heldRows,required TResult Function( List<Notice> notices)  notices,required TResult Function( Settings settings)  settings,required TResult Function( List<Label> labels)  labels,required TResult Function( List<CarriedLabel> labels)  labelsCarried,required TResult Function( String labelId)  labelCreated,required TResult Function( List<Device> devices)  devices,}) {final _that = this;
switch (_that) {
case Reply_Started():
return started();case Reply_ViewOpened():
return viewOpened(_that.viewId);case Reply_ViewClosed():
return viewClosed();case Reply_Counted():
return counted(_that.count,_that.pinnedCount,_that.archivedCount);case Reply_Window():
return window(_that.cards);case Reply_NoteCreated():
return noteCreated(_that.noteId);case Reply_ActedOnNotes():
return actedOnNotes(_that.applied,_that.refused);case Reply_Done():
return done();case Reply_Accepted():
return accepted();case Reply_PassFinished():
return passFinished(_that.outcome);case Reply_TrashWindow():
return trashWindow(_that.days);case Reply_Refused():
return refused(_that.failure);case Reply_NoteRead():
return noteRead(_that.note);case Reply_Edited():
return edited(_that.changed,_that.automatic,_that.caret,_that.anchorId,_that.canUndo,_that.canRedo);case Reply_CaretHeld():
return caretHeld(_that.anchorId);case Reply_CaretAt():
return caretAt(_that.at);case Reply_MarksOn():
return marksOn(_that.bold,_that.italic,_that.underline);case Reply_Bytes():
return bytes(_that.bytes);case Reply_Phase():
return phase(_that.phase);case Reply_ServerDescribed():
return serverDescribed(_that.server);case Reply_AddressVerdict():
return addressVerdict(_that.verdict,_that.completedAddress);case Reply_AccountCreated():
return accountCreated(_that.accountId,_that.apiKey);case Reply_Enrolled():
return enrolled(_that.accountId,_that.deviceId);case Reply_Opened():
return opened(_that.bootstrap);case Reply_Passphrase():
return passphrase(_that.set_);case Reply_KeysRestored():
return keysRestored(_that.alreadyRestored);case Reply_RecoveryKit():
return recoveryKit(_that.serverUrl,_that.apiKey,_that.recoveryCode);case Reply_ApiKeys():
return apiKeys(_that.keys);case Reply_ApiKeyMinted():
return apiKeyMinted(_that.keyId,_that.apiKey);case Reply_Status():
return status(_that.status);case Reply_Schedule():
return schedule(_that.schedule);case Reply_HeldRows():
return heldRows(_that.held,_that.quarantined);case Reply_Notices():
return notices(_that.notices);case Reply_Settings():
return settings(_that.settings);case Reply_Labels():
return labels(_that.labels);case Reply_LabelsCarried():
return labelsCarried(_that.labels);case Reply_LabelCreated():
return labelCreated(_that.labelId);case Reply_Devices():
return devices(_that.devices);}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  started,TResult? Function( String viewId)?  viewOpened,TResult? Function()?  viewClosed,TResult? Function( int count,  int pinnedCount,  int archivedCount)?  counted,TResult? Function( List<Card> cards)?  window,TResult? Function( String noteId)?  noteCreated,TResult? Function( List<String> applied,  List<NoteRefusal> refused)?  actedOnNotes,TResult? Function()?  done,TResult? Function()?  accepted,TResult? Function( PassOutcome outcome)?  passFinished,TResult? Function( int days)?  trashWindow,TResult? Function( Failure failure)?  refused,TResult? Function( Note note)?  noteRead,TResult? Function( bool changed,  bool automatic,  int? caret,  int? anchorId,  bool canUndo,  bool canRedo)?  edited,TResult? Function( int anchorId)?  caretHeld,TResult? Function( int at)?  caretAt,TResult? Function( bool bold,  bool italic,  bool underline)?  marksOn,TResult? Function( Uint8List bytes)?  bytes,TResult? Function( Phase phase)?  phase,TResult? Function( ServerDescription server)?  serverDescribed,TResult? Function( AddressVerdict verdict,  String? completedAddress)?  addressVerdict,TResult? Function( String accountId,  SecretString apiKey)?  accountCreated,TResult? Function( String accountId,  String deviceId)?  enrolled,TResult? Function( PassOutcome bootstrap)?  opened,TResult? Function( bool set_)?  passphrase,TResult? Function( bool alreadyRestored)?  keysRestored,TResult? Function( String serverUrl,  SecretString apiKey,  SecretString recoveryCode)?  recoveryKit,TResult? Function( List<ApiKey> keys)?  apiKeys,TResult? Function( String keyId,  SecretString apiKey)?  apiKeyMinted,TResult? Function( Status status)?  status,TResult? Function( Schedule schedule)?  schedule,TResult? Function( List<HeldRow> held,  List<QuarantinedRow> quarantined)?  heldRows,TResult? Function( List<Notice> notices)?  notices,TResult? Function( Settings settings)?  settings,TResult? Function( List<Label> labels)?  labels,TResult? Function( List<CarriedLabel> labels)?  labelsCarried,TResult? Function( String labelId)?  labelCreated,TResult? Function( List<Device> devices)?  devices,}) {final _that = this;
switch (_that) {
case Reply_Started() when started != null:
return started();case Reply_ViewOpened() when viewOpened != null:
return viewOpened(_that.viewId);case Reply_ViewClosed() when viewClosed != null:
return viewClosed();case Reply_Counted() when counted != null:
return counted(_that.count,_that.pinnedCount,_that.archivedCount);case Reply_Window() when window != null:
return window(_that.cards);case Reply_NoteCreated() when noteCreated != null:
return noteCreated(_that.noteId);case Reply_ActedOnNotes() when actedOnNotes != null:
return actedOnNotes(_that.applied,_that.refused);case Reply_Done() when done != null:
return done();case Reply_Accepted() when accepted != null:
return accepted();case Reply_PassFinished() when passFinished != null:
return passFinished(_that.outcome);case Reply_TrashWindow() when trashWindow != null:
return trashWindow(_that.days);case Reply_Refused() when refused != null:
return refused(_that.failure);case Reply_NoteRead() when noteRead != null:
return noteRead(_that.note);case Reply_Edited() when edited != null:
return edited(_that.changed,_that.automatic,_that.caret,_that.anchorId,_that.canUndo,_that.canRedo);case Reply_CaretHeld() when caretHeld != null:
return caretHeld(_that.anchorId);case Reply_CaretAt() when caretAt != null:
return caretAt(_that.at);case Reply_MarksOn() when marksOn != null:
return marksOn(_that.bold,_that.italic,_that.underline);case Reply_Bytes() when bytes != null:
return bytes(_that.bytes);case Reply_Phase() when phase != null:
return phase(_that.phase);case Reply_ServerDescribed() when serverDescribed != null:
return serverDescribed(_that.server);case Reply_AddressVerdict() when addressVerdict != null:
return addressVerdict(_that.verdict,_that.completedAddress);case Reply_AccountCreated() when accountCreated != null:
return accountCreated(_that.accountId,_that.apiKey);case Reply_Enrolled() when enrolled != null:
return enrolled(_that.accountId,_that.deviceId);case Reply_Opened() when opened != null:
return opened(_that.bootstrap);case Reply_Passphrase() when passphrase != null:
return passphrase(_that.set_);case Reply_KeysRestored() when keysRestored != null:
return keysRestored(_that.alreadyRestored);case Reply_RecoveryKit() when recoveryKit != null:
return recoveryKit(_that.serverUrl,_that.apiKey,_that.recoveryCode);case Reply_ApiKeys() when apiKeys != null:
return apiKeys(_that.keys);case Reply_ApiKeyMinted() when apiKeyMinted != null:
return apiKeyMinted(_that.keyId,_that.apiKey);case Reply_Status() when status != null:
return status(_that.status);case Reply_Schedule() when schedule != null:
return schedule(_that.schedule);case Reply_HeldRows() when heldRows != null:
return heldRows(_that.held,_that.quarantined);case Reply_Notices() when notices != null:
return notices(_that.notices);case Reply_Settings() when settings != null:
return settings(_that.settings);case Reply_Labels() when labels != null:
return labels(_that.labels);case Reply_LabelsCarried() when labelsCarried != null:
return labelsCarried(_that.labels);case Reply_LabelCreated() when labelCreated != null:
return labelCreated(_that.labelId);case Reply_Devices() when devices != null:
return devices(_that.devices);case _:
  return null;

}
}

}

/// @nodoc


class Reply_Started extends Reply {
  const Reply_Started(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Started);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Reply.started()';
}


}




/// @nodoc


class Reply_ViewOpened extends Reply {
  const Reply_ViewOpened({required this.viewId}): super._();
  

 final  String viewId;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_ViewOpenedCopyWith<Reply_ViewOpened> get copyWith => _$Reply_ViewOpenedCopyWithImpl<Reply_ViewOpened>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_ViewOpened&&(identical(other.viewId, viewId) || other.viewId == viewId));
}


@override
int get hashCode => Object.hash(runtimeType,viewId);

@override
String toString() {
  return 'Reply.viewOpened(viewId: $viewId)';
}


}

/// @nodoc
abstract mixin class $Reply_ViewOpenedCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_ViewOpenedCopyWith(Reply_ViewOpened value, $Res Function(Reply_ViewOpened) _then) = _$Reply_ViewOpenedCopyWithImpl;
@useResult
$Res call({
 String viewId
});




}
/// @nodoc
class _$Reply_ViewOpenedCopyWithImpl<$Res>
    implements $Reply_ViewOpenedCopyWith<$Res> {
  _$Reply_ViewOpenedCopyWithImpl(this._self, this._then);

  final Reply_ViewOpened _self;
  final $Res Function(Reply_ViewOpened) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? viewId = null,}) {
  return _then(Reply_ViewOpened(
viewId: null == viewId ? _self.viewId : viewId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Reply_ViewClosed extends Reply {
  const Reply_ViewClosed(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_ViewClosed);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Reply.viewClosed()';
}


}




/// @nodoc


class Reply_Counted extends Reply {
  const Reply_Counted({required this.count, required this.pinnedCount, required this.archivedCount}): super._();
  

 final  int count;
 final  int pinnedCount;
/// How many of the trailing cards stand in the Archive section:
/// the archived notes of a label's view, and 0 in every other.
 final  int archivedCount;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_CountedCopyWith<Reply_Counted> get copyWith => _$Reply_CountedCopyWithImpl<Reply_Counted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Counted&&(identical(other.count, count) || other.count == count)&&(identical(other.pinnedCount, pinnedCount) || other.pinnedCount == pinnedCount)&&(identical(other.archivedCount, archivedCount) || other.archivedCount == archivedCount));
}


@override
int get hashCode => Object.hash(runtimeType,count,pinnedCount,archivedCount);

@override
String toString() {
  return 'Reply.counted(count: $count, pinnedCount: $pinnedCount, archivedCount: $archivedCount)';
}


}

/// @nodoc
abstract mixin class $Reply_CountedCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_CountedCopyWith(Reply_Counted value, $Res Function(Reply_Counted) _then) = _$Reply_CountedCopyWithImpl;
@useResult
$Res call({
 int count, int pinnedCount, int archivedCount
});




}
/// @nodoc
class _$Reply_CountedCopyWithImpl<$Res>
    implements $Reply_CountedCopyWith<$Res> {
  _$Reply_CountedCopyWithImpl(this._self, this._then);

  final Reply_Counted _self;
  final $Res Function(Reply_Counted) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? count = null,Object? pinnedCount = null,Object? archivedCount = null,}) {
  return _then(Reply_Counted(
count: null == count ? _self.count : count // ignore: cast_nullable_to_non_nullable
as int,pinnedCount: null == pinnedCount ? _self.pinnedCount : pinnedCount // ignore: cast_nullable_to_non_nullable
as int,archivedCount: null == archivedCount ? _self.archivedCount : archivedCount // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Reply_Window extends Reply {
  const Reply_Window({required final  List<Card> cards}): _cards = cards,super._();
  

 final  List<Card> _cards;
 List<Card> get cards {
  if (_cards is EqualUnmodifiableListView) return _cards;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_cards);
}


/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_WindowCopyWith<Reply_Window> get copyWith => _$Reply_WindowCopyWithImpl<Reply_Window>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Window&&const DeepCollectionEquality().equals(other._cards, _cards));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_cards));

@override
String toString() {
  return 'Reply.window(cards: $cards)';
}


}

/// @nodoc
abstract mixin class $Reply_WindowCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_WindowCopyWith(Reply_Window value, $Res Function(Reply_Window) _then) = _$Reply_WindowCopyWithImpl;
@useResult
$Res call({
 List<Card> cards
});




}
/// @nodoc
class _$Reply_WindowCopyWithImpl<$Res>
    implements $Reply_WindowCopyWith<$Res> {
  _$Reply_WindowCopyWithImpl(this._self, this._then);

  final Reply_Window _self;
  final $Res Function(Reply_Window) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? cards = null,}) {
  return _then(Reply_Window(
cards: null == cards ? _self._cards : cards // ignore: cast_nullable_to_non_nullable
as List<Card>,
  ));
}


}

/// @nodoc


class Reply_NoteCreated extends Reply {
  const Reply_NoteCreated({required this.noteId}): super._();
  

 final  String noteId;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_NoteCreatedCopyWith<Reply_NoteCreated> get copyWith => _$Reply_NoteCreatedCopyWithImpl<Reply_NoteCreated>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_NoteCreated&&(identical(other.noteId, noteId) || other.noteId == noteId));
}


@override
int get hashCode => Object.hash(runtimeType,noteId);

@override
String toString() {
  return 'Reply.noteCreated(noteId: $noteId)';
}


}

/// @nodoc
abstract mixin class $Reply_NoteCreatedCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_NoteCreatedCopyWith(Reply_NoteCreated value, $Res Function(Reply_NoteCreated) _then) = _$Reply_NoteCreatedCopyWithImpl;
@useResult
$Res call({
 String noteId
});




}
/// @nodoc
class _$Reply_NoteCreatedCopyWithImpl<$Res>
    implements $Reply_NoteCreatedCopyWith<$Res> {
  _$Reply_NoteCreatedCopyWithImpl(this._self, this._then);

  final Reply_NoteCreated _self;
  final $Res Function(Reply_NoteCreated) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? noteId = null,}) {
  return _then(Reply_NoteCreated(
noteId: null == noteId ? _self.noteId : noteId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Reply_ActedOnNotes extends Reply {
  const Reply_ActedOnNotes({required final  List<String> applied, required final  List<NoteRefusal> refused}): _applied = applied,_refused = refused,super._();
  

/// In the order sent; for an emptying, the notes deleted, in id
/// order.
 final  List<String> _applied;
/// In the order sent; for an emptying, the notes deleted, in id
/// order.
 List<String> get applied {
  if (_applied is EqualUnmodifiableListView) return _applied;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_applied);
}

 final  List<NoteRefusal> _refused;
 List<NoteRefusal> get refused {
  if (_refused is EqualUnmodifiableListView) return _refused;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_refused);
}


/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_ActedOnNotesCopyWith<Reply_ActedOnNotes> get copyWith => _$Reply_ActedOnNotesCopyWithImpl<Reply_ActedOnNotes>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_ActedOnNotes&&const DeepCollectionEquality().equals(other._applied, _applied)&&const DeepCollectionEquality().equals(other._refused, _refused));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_applied),const DeepCollectionEquality().hash(_refused));

@override
String toString() {
  return 'Reply.actedOnNotes(applied: $applied, refused: $refused)';
}


}

/// @nodoc
abstract mixin class $Reply_ActedOnNotesCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_ActedOnNotesCopyWith(Reply_ActedOnNotes value, $Res Function(Reply_ActedOnNotes) _then) = _$Reply_ActedOnNotesCopyWithImpl;
@useResult
$Res call({
 List<String> applied, List<NoteRefusal> refused
});




}
/// @nodoc
class _$Reply_ActedOnNotesCopyWithImpl<$Res>
    implements $Reply_ActedOnNotesCopyWith<$Res> {
  _$Reply_ActedOnNotesCopyWithImpl(this._self, this._then);

  final Reply_ActedOnNotes _self;
  final $Res Function(Reply_ActedOnNotes) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? applied = null,Object? refused = null,}) {
  return _then(Reply_ActedOnNotes(
applied: null == applied ? _self._applied : applied // ignore: cast_nullable_to_non_nullable
as List<String>,refused: null == refused ? _self._refused : refused // ignore: cast_nullable_to_non_nullable
as List<NoteRefusal>,
  ));
}


}

/// @nodoc


class Reply_Done extends Reply {
  const Reply_Done(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Done);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Reply.done()';
}


}




/// @nodoc


class Reply_Accepted extends Reply {
  const Reply_Accepted(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Accepted);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Reply.accepted()';
}


}




/// @nodoc


class Reply_PassFinished extends Reply {
  const Reply_PassFinished({required this.outcome}): super._();
  

 final  PassOutcome outcome;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_PassFinishedCopyWith<Reply_PassFinished> get copyWith => _$Reply_PassFinishedCopyWithImpl<Reply_PassFinished>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_PassFinished&&(identical(other.outcome, outcome) || other.outcome == outcome));
}


@override
int get hashCode => Object.hash(runtimeType,outcome);

@override
String toString() {
  return 'Reply.passFinished(outcome: $outcome)';
}


}

/// @nodoc
abstract mixin class $Reply_PassFinishedCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_PassFinishedCopyWith(Reply_PassFinished value, $Res Function(Reply_PassFinished) _then) = _$Reply_PassFinishedCopyWithImpl;
@useResult
$Res call({
 PassOutcome outcome
});


$PassOutcomeCopyWith<$Res> get outcome;

}
/// @nodoc
class _$Reply_PassFinishedCopyWithImpl<$Res>
    implements $Reply_PassFinishedCopyWith<$Res> {
  _$Reply_PassFinishedCopyWithImpl(this._self, this._then);

  final Reply_PassFinished _self;
  final $Res Function(Reply_PassFinished) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? outcome = null,}) {
  return _then(Reply_PassFinished(
outcome: null == outcome ? _self.outcome : outcome // ignore: cast_nullable_to_non_nullable
as PassOutcome,
  ));
}

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$PassOutcomeCopyWith<$Res> get outcome {
  
  return $PassOutcomeCopyWith<$Res>(_self.outcome, (value) {
    return _then(_self.copyWith(outcome: value));
  });
}
}

/// @nodoc


class Reply_TrashWindow extends Reply {
  const Reply_TrashWindow({required this.days}): super._();
  

 final  int days;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_TrashWindowCopyWith<Reply_TrashWindow> get copyWith => _$Reply_TrashWindowCopyWithImpl<Reply_TrashWindow>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_TrashWindow&&(identical(other.days, days) || other.days == days));
}


@override
int get hashCode => Object.hash(runtimeType,days);

@override
String toString() {
  return 'Reply.trashWindow(days: $days)';
}


}

/// @nodoc
abstract mixin class $Reply_TrashWindowCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_TrashWindowCopyWith(Reply_TrashWindow value, $Res Function(Reply_TrashWindow) _then) = _$Reply_TrashWindowCopyWithImpl;
@useResult
$Res call({
 int days
});




}
/// @nodoc
class _$Reply_TrashWindowCopyWithImpl<$Res>
    implements $Reply_TrashWindowCopyWith<$Res> {
  _$Reply_TrashWindowCopyWithImpl(this._self, this._then);

  final Reply_TrashWindow _self;
  final $Res Function(Reply_TrashWindow) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? days = null,}) {
  return _then(Reply_TrashWindow(
days: null == days ? _self.days : days // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Reply_Refused extends Reply {
  const Reply_Refused({required this.failure}): super._();
  

 final  Failure failure;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_RefusedCopyWith<Reply_Refused> get copyWith => _$Reply_RefusedCopyWithImpl<Reply_Refused>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Refused&&(identical(other.failure, failure) || other.failure == failure));
}


@override
int get hashCode => Object.hash(runtimeType,failure);

@override
String toString() {
  return 'Reply.refused(failure: $failure)';
}


}

/// @nodoc
abstract mixin class $Reply_RefusedCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_RefusedCopyWith(Reply_Refused value, $Res Function(Reply_Refused) _then) = _$Reply_RefusedCopyWithImpl;
@useResult
$Res call({
 Failure failure
});


$FailureCopyWith<$Res> get failure;

}
/// @nodoc
class _$Reply_RefusedCopyWithImpl<$Res>
    implements $Reply_RefusedCopyWith<$Res> {
  _$Reply_RefusedCopyWithImpl(this._self, this._then);

  final Reply_Refused _self;
  final $Res Function(Reply_Refused) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? failure = null,}) {
  return _then(Reply_Refused(
failure: null == failure ? _self.failure : failure // ignore: cast_nullable_to_non_nullable
as Failure,
  ));
}

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$FailureCopyWith<$Res> get failure {
  
  return $FailureCopyWith<$Res>(_self.failure, (value) {
    return _then(_self.copyWith(failure: value));
  });
}
}

/// @nodoc


class Reply_NoteRead extends Reply {
  const Reply_NoteRead({required this.note}): super._();
  

 final  Note note;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_NoteReadCopyWith<Reply_NoteRead> get copyWith => _$Reply_NoteReadCopyWithImpl<Reply_NoteRead>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_NoteRead&&(identical(other.note, note) || other.note == note));
}


@override
int get hashCode => Object.hash(runtimeType,note);

@override
String toString() {
  return 'Reply.noteRead(note: $note)';
}


}

/// @nodoc
abstract mixin class $Reply_NoteReadCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_NoteReadCopyWith(Reply_NoteRead value, $Res Function(Reply_NoteRead) _then) = _$Reply_NoteReadCopyWithImpl;
@useResult
$Res call({
 Note note
});




}
/// @nodoc
class _$Reply_NoteReadCopyWithImpl<$Res>
    implements $Reply_NoteReadCopyWith<$Res> {
  _$Reply_NoteReadCopyWithImpl(this._self, this._then);

  final Reply_NoteRead _self;
  final $Res Function(Reply_NoteRead) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? note = null,}) {
  return _then(Reply_NoteRead(
note: null == note ? _self.note : note // ignore: cast_nullable_to_non_nullable
as Note,
  ));
}


}

/// @nodoc


class Reply_Edited extends Reply {
  const Reply_Edited({required this.changed, required this.automatic, this.caret, this.anchorId, required this.canUndo, required this.canRedo}): super._();
  

 final  bool changed;
 final  bool automatic;
/// Counted in the note as the operation left it, which already
/// counts every change the core absorbed before it — not in the
/// view the operation named.
 final  int? caret;
/// The token of a caret the core holds at `caret`, spent by
/// [`Command::ResolveCaret`] as a held one is: where that caret
/// stands once somebody else's edit has landed after this
/// answer. `None` when `caret` is, and when the core could not
/// hold it. The core keeps one per open note: the next edit's
/// answer replaces it, and the token then answers
/// [`Failure::NoSuchAnchor`].
 final  int? anchorId;
 final  bool canUndo;
 final  bool canRedo;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_EditedCopyWith<Reply_Edited> get copyWith => _$Reply_EditedCopyWithImpl<Reply_Edited>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Edited&&(identical(other.changed, changed) || other.changed == changed)&&(identical(other.automatic, automatic) || other.automatic == automatic)&&(identical(other.caret, caret) || other.caret == caret)&&(identical(other.anchorId, anchorId) || other.anchorId == anchorId)&&(identical(other.canUndo, canUndo) || other.canUndo == canUndo)&&(identical(other.canRedo, canRedo) || other.canRedo == canRedo));
}


@override
int get hashCode => Object.hash(runtimeType,changed,automatic,caret,anchorId,canUndo,canRedo);

@override
String toString() {
  return 'Reply.edited(changed: $changed, automatic: $automatic, caret: $caret, anchorId: $anchorId, canUndo: $canUndo, canRedo: $canRedo)';
}


}

/// @nodoc
abstract mixin class $Reply_EditedCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_EditedCopyWith(Reply_Edited value, $Res Function(Reply_Edited) _then) = _$Reply_EditedCopyWithImpl;
@useResult
$Res call({
 bool changed, bool automatic, int? caret, int? anchorId, bool canUndo, bool canRedo
});




}
/// @nodoc
class _$Reply_EditedCopyWithImpl<$Res>
    implements $Reply_EditedCopyWith<$Res> {
  _$Reply_EditedCopyWithImpl(this._self, this._then);

  final Reply_Edited _self;
  final $Res Function(Reply_Edited) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? changed = null,Object? automatic = null,Object? caret = freezed,Object? anchorId = freezed,Object? canUndo = null,Object? canRedo = null,}) {
  return _then(Reply_Edited(
changed: null == changed ? _self.changed : changed // ignore: cast_nullable_to_non_nullable
as bool,automatic: null == automatic ? _self.automatic : automatic // ignore: cast_nullable_to_non_nullable
as bool,caret: freezed == caret ? _self.caret : caret // ignore: cast_nullable_to_non_nullable
as int?,anchorId: freezed == anchorId ? _self.anchorId : anchorId // ignore: cast_nullable_to_non_nullable
as int?,canUndo: null == canUndo ? _self.canUndo : canUndo // ignore: cast_nullable_to_non_nullable
as bool,canRedo: null == canRedo ? _self.canRedo : canRedo // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Reply_CaretHeld extends Reply {
  const Reply_CaretHeld({required this.anchorId}): super._();
  

 final  int anchorId;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_CaretHeldCopyWith<Reply_CaretHeld> get copyWith => _$Reply_CaretHeldCopyWithImpl<Reply_CaretHeld>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_CaretHeld&&(identical(other.anchorId, anchorId) || other.anchorId == anchorId));
}


@override
int get hashCode => Object.hash(runtimeType,anchorId);

@override
String toString() {
  return 'Reply.caretHeld(anchorId: $anchorId)';
}


}

/// @nodoc
abstract mixin class $Reply_CaretHeldCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_CaretHeldCopyWith(Reply_CaretHeld value, $Res Function(Reply_CaretHeld) _then) = _$Reply_CaretHeldCopyWithImpl;
@useResult
$Res call({
 int anchorId
});




}
/// @nodoc
class _$Reply_CaretHeldCopyWithImpl<$Res>
    implements $Reply_CaretHeldCopyWith<$Res> {
  _$Reply_CaretHeldCopyWithImpl(this._self, this._then);

  final Reply_CaretHeld _self;
  final $Res Function(Reply_CaretHeld) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? anchorId = null,}) {
  return _then(Reply_CaretHeld(
anchorId: null == anchorId ? _self.anchorId : anchorId // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Reply_CaretAt extends Reply {
  const Reply_CaretAt({required this.at}): super._();
  

 final  int at;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_CaretAtCopyWith<Reply_CaretAt> get copyWith => _$Reply_CaretAtCopyWithImpl<Reply_CaretAt>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_CaretAt&&(identical(other.at, at) || other.at == at));
}


@override
int get hashCode => Object.hash(runtimeType,at);

@override
String toString() {
  return 'Reply.caretAt(at: $at)';
}


}

/// @nodoc
abstract mixin class $Reply_CaretAtCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_CaretAtCopyWith(Reply_CaretAt value, $Res Function(Reply_CaretAt) _then) = _$Reply_CaretAtCopyWithImpl;
@useResult
$Res call({
 int at
});




}
/// @nodoc
class _$Reply_CaretAtCopyWithImpl<$Res>
    implements $Reply_CaretAtCopyWith<$Res> {
  _$Reply_CaretAtCopyWithImpl(this._self, this._then);

  final Reply_CaretAt _self;
  final $Res Function(Reply_CaretAt) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? at = null,}) {
  return _then(Reply_CaretAt(
at: null == at ? _self.at : at // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Reply_MarksOn extends Reply {
  const Reply_MarksOn({required this.bold, required this.italic, required this.underline}): super._();
  

 final  bool bold;
 final  bool italic;
 final  bool underline;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_MarksOnCopyWith<Reply_MarksOn> get copyWith => _$Reply_MarksOnCopyWithImpl<Reply_MarksOn>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_MarksOn&&(identical(other.bold, bold) || other.bold == bold)&&(identical(other.italic, italic) || other.italic == italic)&&(identical(other.underline, underline) || other.underline == underline));
}


@override
int get hashCode => Object.hash(runtimeType,bold,italic,underline);

@override
String toString() {
  return 'Reply.marksOn(bold: $bold, italic: $italic, underline: $underline)';
}


}

/// @nodoc
abstract mixin class $Reply_MarksOnCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_MarksOnCopyWith(Reply_MarksOn value, $Res Function(Reply_MarksOn) _then) = _$Reply_MarksOnCopyWithImpl;
@useResult
$Res call({
 bool bold, bool italic, bool underline
});




}
/// @nodoc
class _$Reply_MarksOnCopyWithImpl<$Res>
    implements $Reply_MarksOnCopyWith<$Res> {
  _$Reply_MarksOnCopyWithImpl(this._self, this._then);

  final Reply_MarksOn _self;
  final $Res Function(Reply_MarksOn) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? bold = null,Object? italic = null,Object? underline = null,}) {
  return _then(Reply_MarksOn(
bold: null == bold ? _self.bold : bold // ignore: cast_nullable_to_non_nullable
as bool,italic: null == italic ? _self.italic : italic // ignore: cast_nullable_to_non_nullable
as bool,underline: null == underline ? _self.underline : underline // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Reply_Bytes extends Reply {
  const Reply_Bytes({required this.bytes}): super._();
  

 final  Uint8List bytes;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_BytesCopyWith<Reply_Bytes> get copyWith => _$Reply_BytesCopyWithImpl<Reply_Bytes>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Bytes&&const DeepCollectionEquality().equals(other.bytes, bytes));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(bytes));

@override
String toString() {
  return 'Reply.bytes(bytes: $bytes)';
}


}

/// @nodoc
abstract mixin class $Reply_BytesCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_BytesCopyWith(Reply_Bytes value, $Res Function(Reply_Bytes) _then) = _$Reply_BytesCopyWithImpl;
@useResult
$Res call({
 Uint8List bytes
});




}
/// @nodoc
class _$Reply_BytesCopyWithImpl<$Res>
    implements $Reply_BytesCopyWith<$Res> {
  _$Reply_BytesCopyWithImpl(this._self, this._then);

  final Reply_Bytes _self;
  final $Res Function(Reply_Bytes) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? bytes = null,}) {
  return _then(Reply_Bytes(
bytes: null == bytes ? _self.bytes : bytes // ignore: cast_nullable_to_non_nullable
as Uint8List,
  ));
}


}

/// @nodoc


class Reply_Phase extends Reply {
  const Reply_Phase({required this.phase}): super._();
  

 final  Phase phase;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_PhaseCopyWith<Reply_Phase> get copyWith => _$Reply_PhaseCopyWithImpl<Reply_Phase>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Phase&&(identical(other.phase, phase) || other.phase == phase));
}


@override
int get hashCode => Object.hash(runtimeType,phase);

@override
String toString() {
  return 'Reply.phase(phase: $phase)';
}


}

/// @nodoc
abstract mixin class $Reply_PhaseCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_PhaseCopyWith(Reply_Phase value, $Res Function(Reply_Phase) _then) = _$Reply_PhaseCopyWithImpl;
@useResult
$Res call({
 Phase phase
});


$PhaseCopyWith<$Res> get phase;

}
/// @nodoc
class _$Reply_PhaseCopyWithImpl<$Res>
    implements $Reply_PhaseCopyWith<$Res> {
  _$Reply_PhaseCopyWithImpl(this._self, this._then);

  final Reply_Phase _self;
  final $Res Function(Reply_Phase) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? phase = null,}) {
  return _then(Reply_Phase(
phase: null == phase ? _self.phase : phase // ignore: cast_nullable_to_non_nullable
as Phase,
  ));
}

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$PhaseCopyWith<$Res> get phase {
  
  return $PhaseCopyWith<$Res>(_self.phase, (value) {
    return _then(_self.copyWith(phase: value));
  });
}
}

/// @nodoc


class Reply_ServerDescribed extends Reply {
  const Reply_ServerDescribed({required this.server}): super._();
  

 final  ServerDescription server;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_ServerDescribedCopyWith<Reply_ServerDescribed> get copyWith => _$Reply_ServerDescribedCopyWithImpl<Reply_ServerDescribed>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_ServerDescribed&&(identical(other.server, server) || other.server == server));
}


@override
int get hashCode => Object.hash(runtimeType,server);

@override
String toString() {
  return 'Reply.serverDescribed(server: $server)';
}


}

/// @nodoc
abstract mixin class $Reply_ServerDescribedCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_ServerDescribedCopyWith(Reply_ServerDescribed value, $Res Function(Reply_ServerDescribed) _then) = _$Reply_ServerDescribedCopyWithImpl;
@useResult
$Res call({
 ServerDescription server
});




}
/// @nodoc
class _$Reply_ServerDescribedCopyWithImpl<$Res>
    implements $Reply_ServerDescribedCopyWith<$Res> {
  _$Reply_ServerDescribedCopyWithImpl(this._self, this._then);

  final Reply_ServerDescribed _self;
  final $Res Function(Reply_ServerDescribed) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? server = null,}) {
  return _then(Reply_ServerDescribed(
server: null == server ? _self.server : server // ignore: cast_nullable_to_non_nullable
as ServerDescription,
  ));
}


}

/// @nodoc


class Reply_AddressVerdict extends Reply {
  const Reply_AddressVerdict({required this.verdict, this.completedAddress}): super._();
  

 final  AddressVerdict verdict;
 final  String? completedAddress;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_AddressVerdictCopyWith<Reply_AddressVerdict> get copyWith => _$Reply_AddressVerdictCopyWithImpl<Reply_AddressVerdict>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_AddressVerdict&&(identical(other.verdict, verdict) || other.verdict == verdict)&&(identical(other.completedAddress, completedAddress) || other.completedAddress == completedAddress));
}


@override
int get hashCode => Object.hash(runtimeType,verdict,completedAddress);

@override
String toString() {
  return 'Reply.addressVerdict(verdict: $verdict, completedAddress: $completedAddress)';
}


}

/// @nodoc
abstract mixin class $Reply_AddressVerdictCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_AddressVerdictCopyWith(Reply_AddressVerdict value, $Res Function(Reply_AddressVerdict) _then) = _$Reply_AddressVerdictCopyWithImpl;
@useResult
$Res call({
 AddressVerdict verdict, String? completedAddress
});




}
/// @nodoc
class _$Reply_AddressVerdictCopyWithImpl<$Res>
    implements $Reply_AddressVerdictCopyWith<$Res> {
  _$Reply_AddressVerdictCopyWithImpl(this._self, this._then);

  final Reply_AddressVerdict _self;
  final $Res Function(Reply_AddressVerdict) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? verdict = null,Object? completedAddress = freezed,}) {
  return _then(Reply_AddressVerdict(
verdict: null == verdict ? _self.verdict : verdict // ignore: cast_nullable_to_non_nullable
as AddressVerdict,completedAddress: freezed == completedAddress ? _self.completedAddress : completedAddress // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc


class Reply_AccountCreated extends Reply {
  const Reply_AccountCreated({required this.accountId, required this.apiKey}): super._();
  

 final  String accountId;
 final  SecretString apiKey;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_AccountCreatedCopyWith<Reply_AccountCreated> get copyWith => _$Reply_AccountCreatedCopyWithImpl<Reply_AccountCreated>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_AccountCreated&&(identical(other.accountId, accountId) || other.accountId == accountId)&&(identical(other.apiKey, apiKey) || other.apiKey == apiKey));
}


@override
int get hashCode => Object.hash(runtimeType,accountId,apiKey);

@override
String toString() {
  return 'Reply.accountCreated(accountId: $accountId, apiKey: $apiKey)';
}


}

/// @nodoc
abstract mixin class $Reply_AccountCreatedCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_AccountCreatedCopyWith(Reply_AccountCreated value, $Res Function(Reply_AccountCreated) _then) = _$Reply_AccountCreatedCopyWithImpl;
@useResult
$Res call({
 String accountId, SecretString apiKey
});




}
/// @nodoc
class _$Reply_AccountCreatedCopyWithImpl<$Res>
    implements $Reply_AccountCreatedCopyWith<$Res> {
  _$Reply_AccountCreatedCopyWithImpl(this._self, this._then);

  final Reply_AccountCreated _self;
  final $Res Function(Reply_AccountCreated) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? accountId = null,Object? apiKey = null,}) {
  return _then(Reply_AccountCreated(
accountId: null == accountId ? _self.accountId : accountId // ignore: cast_nullable_to_non_nullable
as String,apiKey: null == apiKey ? _self.apiKey : apiKey // ignore: cast_nullable_to_non_nullable
as SecretString,
  ));
}


}

/// @nodoc


class Reply_Enrolled extends Reply {
  const Reply_Enrolled({required this.accountId, required this.deviceId}): super._();
  

 final  String accountId;
 final  String deviceId;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_EnrolledCopyWith<Reply_Enrolled> get copyWith => _$Reply_EnrolledCopyWithImpl<Reply_Enrolled>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Enrolled&&(identical(other.accountId, accountId) || other.accountId == accountId)&&(identical(other.deviceId, deviceId) || other.deviceId == deviceId));
}


@override
int get hashCode => Object.hash(runtimeType,accountId,deviceId);

@override
String toString() {
  return 'Reply.enrolled(accountId: $accountId, deviceId: $deviceId)';
}


}

/// @nodoc
abstract mixin class $Reply_EnrolledCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_EnrolledCopyWith(Reply_Enrolled value, $Res Function(Reply_Enrolled) _then) = _$Reply_EnrolledCopyWithImpl;
@useResult
$Res call({
 String accountId, String deviceId
});




}
/// @nodoc
class _$Reply_EnrolledCopyWithImpl<$Res>
    implements $Reply_EnrolledCopyWith<$Res> {
  _$Reply_EnrolledCopyWithImpl(this._self, this._then);

  final Reply_Enrolled _self;
  final $Res Function(Reply_Enrolled) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? accountId = null,Object? deviceId = null,}) {
  return _then(Reply_Enrolled(
accountId: null == accountId ? _self.accountId : accountId // ignore: cast_nullable_to_non_nullable
as String,deviceId: null == deviceId ? _self.deviceId : deviceId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Reply_Opened extends Reply {
  const Reply_Opened({required this.bootstrap}): super._();
  

 final  PassOutcome bootstrap;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_OpenedCopyWith<Reply_Opened> get copyWith => _$Reply_OpenedCopyWithImpl<Reply_Opened>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Opened&&(identical(other.bootstrap, bootstrap) || other.bootstrap == bootstrap));
}


@override
int get hashCode => Object.hash(runtimeType,bootstrap);

@override
String toString() {
  return 'Reply.opened(bootstrap: $bootstrap)';
}


}

/// @nodoc
abstract mixin class $Reply_OpenedCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_OpenedCopyWith(Reply_Opened value, $Res Function(Reply_Opened) _then) = _$Reply_OpenedCopyWithImpl;
@useResult
$Res call({
 PassOutcome bootstrap
});


$PassOutcomeCopyWith<$Res> get bootstrap;

}
/// @nodoc
class _$Reply_OpenedCopyWithImpl<$Res>
    implements $Reply_OpenedCopyWith<$Res> {
  _$Reply_OpenedCopyWithImpl(this._self, this._then);

  final Reply_Opened _self;
  final $Res Function(Reply_Opened) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? bootstrap = null,}) {
  return _then(Reply_Opened(
bootstrap: null == bootstrap ? _self.bootstrap : bootstrap // ignore: cast_nullable_to_non_nullable
as PassOutcome,
  ));
}

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$PassOutcomeCopyWith<$Res> get bootstrap {
  
  return $PassOutcomeCopyWith<$Res>(_self.bootstrap, (value) {
    return _then(_self.copyWith(bootstrap: value));
  });
}
}

/// @nodoc


class Reply_Passphrase extends Reply {
  const Reply_Passphrase({required this.set_}): super._();
  

 final  bool set_;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_PassphraseCopyWith<Reply_Passphrase> get copyWith => _$Reply_PassphraseCopyWithImpl<Reply_Passphrase>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Passphrase&&(identical(other.set_, set_) || other.set_ == set_));
}


@override
int get hashCode => Object.hash(runtimeType,set_);

@override
String toString() {
  return 'Reply.passphrase(set_: $set_)';
}


}

/// @nodoc
abstract mixin class $Reply_PassphraseCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_PassphraseCopyWith(Reply_Passphrase value, $Res Function(Reply_Passphrase) _then) = _$Reply_PassphraseCopyWithImpl;
@useResult
$Res call({
 bool set_
});




}
/// @nodoc
class _$Reply_PassphraseCopyWithImpl<$Res>
    implements $Reply_PassphraseCopyWith<$Res> {
  _$Reply_PassphraseCopyWithImpl(this._self, this._then);

  final Reply_Passphrase _self;
  final $Res Function(Reply_Passphrase) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? set_ = null,}) {
  return _then(Reply_Passphrase(
set_: null == set_ ? _self.set_ : set_ // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Reply_KeysRestored extends Reply {
  const Reply_KeysRestored({required this.alreadyRestored}): super._();
  

 final  bool alreadyRestored;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_KeysRestoredCopyWith<Reply_KeysRestored> get copyWith => _$Reply_KeysRestoredCopyWithImpl<Reply_KeysRestored>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_KeysRestored&&(identical(other.alreadyRestored, alreadyRestored) || other.alreadyRestored == alreadyRestored));
}


@override
int get hashCode => Object.hash(runtimeType,alreadyRestored);

@override
String toString() {
  return 'Reply.keysRestored(alreadyRestored: $alreadyRestored)';
}


}

/// @nodoc
abstract mixin class $Reply_KeysRestoredCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_KeysRestoredCopyWith(Reply_KeysRestored value, $Res Function(Reply_KeysRestored) _then) = _$Reply_KeysRestoredCopyWithImpl;
@useResult
$Res call({
 bool alreadyRestored
});




}
/// @nodoc
class _$Reply_KeysRestoredCopyWithImpl<$Res>
    implements $Reply_KeysRestoredCopyWith<$Res> {
  _$Reply_KeysRestoredCopyWithImpl(this._self, this._then);

  final Reply_KeysRestored _self;
  final $Res Function(Reply_KeysRestored) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? alreadyRestored = null,}) {
  return _then(Reply_KeysRestored(
alreadyRestored: null == alreadyRestored ? _self.alreadyRestored : alreadyRestored // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Reply_RecoveryKit extends Reply {
  const Reply_RecoveryKit({required this.serverUrl, required this.apiKey, required this.recoveryCode}): super._();
  

 final  String serverUrl;
 final  SecretString apiKey;
 final  SecretString recoveryCode;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_RecoveryKitCopyWith<Reply_RecoveryKit> get copyWith => _$Reply_RecoveryKitCopyWithImpl<Reply_RecoveryKit>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_RecoveryKit&&(identical(other.serverUrl, serverUrl) || other.serverUrl == serverUrl)&&(identical(other.apiKey, apiKey) || other.apiKey == apiKey)&&(identical(other.recoveryCode, recoveryCode) || other.recoveryCode == recoveryCode));
}


@override
int get hashCode => Object.hash(runtimeType,serverUrl,apiKey,recoveryCode);

@override
String toString() {
  return 'Reply.recoveryKit(serverUrl: $serverUrl, apiKey: $apiKey, recoveryCode: $recoveryCode)';
}


}

/// @nodoc
abstract mixin class $Reply_RecoveryKitCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_RecoveryKitCopyWith(Reply_RecoveryKit value, $Res Function(Reply_RecoveryKit) _then) = _$Reply_RecoveryKitCopyWithImpl;
@useResult
$Res call({
 String serverUrl, SecretString apiKey, SecretString recoveryCode
});




}
/// @nodoc
class _$Reply_RecoveryKitCopyWithImpl<$Res>
    implements $Reply_RecoveryKitCopyWith<$Res> {
  _$Reply_RecoveryKitCopyWithImpl(this._self, this._then);

  final Reply_RecoveryKit _self;
  final $Res Function(Reply_RecoveryKit) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? serverUrl = null,Object? apiKey = null,Object? recoveryCode = null,}) {
  return _then(Reply_RecoveryKit(
serverUrl: null == serverUrl ? _self.serverUrl : serverUrl // ignore: cast_nullable_to_non_nullable
as String,apiKey: null == apiKey ? _self.apiKey : apiKey // ignore: cast_nullable_to_non_nullable
as SecretString,recoveryCode: null == recoveryCode ? _self.recoveryCode : recoveryCode // ignore: cast_nullable_to_non_nullable
as SecretString,
  ));
}


}

/// @nodoc


class Reply_ApiKeys extends Reply {
  const Reply_ApiKeys({required final  List<ApiKey> keys}): _keys = keys,super._();
  

 final  List<ApiKey> _keys;
 List<ApiKey> get keys {
  if (_keys is EqualUnmodifiableListView) return _keys;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_keys);
}


/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_ApiKeysCopyWith<Reply_ApiKeys> get copyWith => _$Reply_ApiKeysCopyWithImpl<Reply_ApiKeys>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_ApiKeys&&const DeepCollectionEquality().equals(other._keys, _keys));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_keys));

@override
String toString() {
  return 'Reply.apiKeys(keys: $keys)';
}


}

/// @nodoc
abstract mixin class $Reply_ApiKeysCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_ApiKeysCopyWith(Reply_ApiKeys value, $Res Function(Reply_ApiKeys) _then) = _$Reply_ApiKeysCopyWithImpl;
@useResult
$Res call({
 List<ApiKey> keys
});




}
/// @nodoc
class _$Reply_ApiKeysCopyWithImpl<$Res>
    implements $Reply_ApiKeysCopyWith<$Res> {
  _$Reply_ApiKeysCopyWithImpl(this._self, this._then);

  final Reply_ApiKeys _self;
  final $Res Function(Reply_ApiKeys) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? keys = null,}) {
  return _then(Reply_ApiKeys(
keys: null == keys ? _self._keys : keys // ignore: cast_nullable_to_non_nullable
as List<ApiKey>,
  ));
}


}

/// @nodoc


class Reply_ApiKeyMinted extends Reply {
  const Reply_ApiKeyMinted({required this.keyId, required this.apiKey}): super._();
  

 final  String keyId;
 final  SecretString apiKey;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_ApiKeyMintedCopyWith<Reply_ApiKeyMinted> get copyWith => _$Reply_ApiKeyMintedCopyWithImpl<Reply_ApiKeyMinted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_ApiKeyMinted&&(identical(other.keyId, keyId) || other.keyId == keyId)&&(identical(other.apiKey, apiKey) || other.apiKey == apiKey));
}


@override
int get hashCode => Object.hash(runtimeType,keyId,apiKey);

@override
String toString() {
  return 'Reply.apiKeyMinted(keyId: $keyId, apiKey: $apiKey)';
}


}

/// @nodoc
abstract mixin class $Reply_ApiKeyMintedCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_ApiKeyMintedCopyWith(Reply_ApiKeyMinted value, $Res Function(Reply_ApiKeyMinted) _then) = _$Reply_ApiKeyMintedCopyWithImpl;
@useResult
$Res call({
 String keyId, SecretString apiKey
});




}
/// @nodoc
class _$Reply_ApiKeyMintedCopyWithImpl<$Res>
    implements $Reply_ApiKeyMintedCopyWith<$Res> {
  _$Reply_ApiKeyMintedCopyWithImpl(this._self, this._then);

  final Reply_ApiKeyMinted _self;
  final $Res Function(Reply_ApiKeyMinted) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? keyId = null,Object? apiKey = null,}) {
  return _then(Reply_ApiKeyMinted(
keyId: null == keyId ? _self.keyId : keyId // ignore: cast_nullable_to_non_nullable
as String,apiKey: null == apiKey ? _self.apiKey : apiKey // ignore: cast_nullable_to_non_nullable
as SecretString,
  ));
}


}

/// @nodoc


class Reply_Status extends Reply {
  const Reply_Status({required this.status}): super._();
  

 final  Status status;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_StatusCopyWith<Reply_Status> get copyWith => _$Reply_StatusCopyWithImpl<Reply_Status>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Status&&(identical(other.status, status) || other.status == status));
}


@override
int get hashCode => Object.hash(runtimeType,status);

@override
String toString() {
  return 'Reply.status(status: $status)';
}


}

/// @nodoc
abstract mixin class $Reply_StatusCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_StatusCopyWith(Reply_Status value, $Res Function(Reply_Status) _then) = _$Reply_StatusCopyWithImpl;
@useResult
$Res call({
 Status status
});




}
/// @nodoc
class _$Reply_StatusCopyWithImpl<$Res>
    implements $Reply_StatusCopyWith<$Res> {
  _$Reply_StatusCopyWithImpl(this._self, this._then);

  final Reply_Status _self;
  final $Res Function(Reply_Status) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? status = null,}) {
  return _then(Reply_Status(
status: null == status ? _self.status : status // ignore: cast_nullable_to_non_nullable
as Status,
  ));
}


}

/// @nodoc


class Reply_Schedule extends Reply {
  const Reply_Schedule({required this.schedule}): super._();
  

 final  Schedule schedule;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_ScheduleCopyWith<Reply_Schedule> get copyWith => _$Reply_ScheduleCopyWithImpl<Reply_Schedule>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Schedule&&(identical(other.schedule, schedule) || other.schedule == schedule));
}


@override
int get hashCode => Object.hash(runtimeType,schedule);

@override
String toString() {
  return 'Reply.schedule(schedule: $schedule)';
}


}

/// @nodoc
abstract mixin class $Reply_ScheduleCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_ScheduleCopyWith(Reply_Schedule value, $Res Function(Reply_Schedule) _then) = _$Reply_ScheduleCopyWithImpl;
@useResult
$Res call({
 Schedule schedule
});




}
/// @nodoc
class _$Reply_ScheduleCopyWithImpl<$Res>
    implements $Reply_ScheduleCopyWith<$Res> {
  _$Reply_ScheduleCopyWithImpl(this._self, this._then);

  final Reply_Schedule _self;
  final $Res Function(Reply_Schedule) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? schedule = null,}) {
  return _then(Reply_Schedule(
schedule: null == schedule ? _self.schedule : schedule // ignore: cast_nullable_to_non_nullable
as Schedule,
  ));
}


}

/// @nodoc


class Reply_HeldRows extends Reply {
  const Reply_HeldRows({required final  List<HeldRow> held, required final  List<QuarantinedRow> quarantined}): _held = held,_quarantined = quarantined,super._();
  

 final  List<HeldRow> _held;
 List<HeldRow> get held {
  if (_held is EqualUnmodifiableListView) return _held;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_held);
}

 final  List<QuarantinedRow> _quarantined;
 List<QuarantinedRow> get quarantined {
  if (_quarantined is EqualUnmodifiableListView) return _quarantined;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_quarantined);
}


/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_HeldRowsCopyWith<Reply_HeldRows> get copyWith => _$Reply_HeldRowsCopyWithImpl<Reply_HeldRows>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_HeldRows&&const DeepCollectionEquality().equals(other._held, _held)&&const DeepCollectionEquality().equals(other._quarantined, _quarantined));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_held),const DeepCollectionEquality().hash(_quarantined));

@override
String toString() {
  return 'Reply.heldRows(held: $held, quarantined: $quarantined)';
}


}

/// @nodoc
abstract mixin class $Reply_HeldRowsCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_HeldRowsCopyWith(Reply_HeldRows value, $Res Function(Reply_HeldRows) _then) = _$Reply_HeldRowsCopyWithImpl;
@useResult
$Res call({
 List<HeldRow> held, List<QuarantinedRow> quarantined
});




}
/// @nodoc
class _$Reply_HeldRowsCopyWithImpl<$Res>
    implements $Reply_HeldRowsCopyWith<$Res> {
  _$Reply_HeldRowsCopyWithImpl(this._self, this._then);

  final Reply_HeldRows _self;
  final $Res Function(Reply_HeldRows) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? held = null,Object? quarantined = null,}) {
  return _then(Reply_HeldRows(
held: null == held ? _self._held : held // ignore: cast_nullable_to_non_nullable
as List<HeldRow>,quarantined: null == quarantined ? _self._quarantined : quarantined // ignore: cast_nullable_to_non_nullable
as List<QuarantinedRow>,
  ));
}


}

/// @nodoc


class Reply_Notices extends Reply {
  const Reply_Notices({required final  List<Notice> notices}): _notices = notices,super._();
  

 final  List<Notice> _notices;
 List<Notice> get notices {
  if (_notices is EqualUnmodifiableListView) return _notices;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_notices);
}


/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_NoticesCopyWith<Reply_Notices> get copyWith => _$Reply_NoticesCopyWithImpl<Reply_Notices>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Notices&&const DeepCollectionEquality().equals(other._notices, _notices));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_notices));

@override
String toString() {
  return 'Reply.notices(notices: $notices)';
}


}

/// @nodoc
abstract mixin class $Reply_NoticesCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_NoticesCopyWith(Reply_Notices value, $Res Function(Reply_Notices) _then) = _$Reply_NoticesCopyWithImpl;
@useResult
$Res call({
 List<Notice> notices
});




}
/// @nodoc
class _$Reply_NoticesCopyWithImpl<$Res>
    implements $Reply_NoticesCopyWith<$Res> {
  _$Reply_NoticesCopyWithImpl(this._self, this._then);

  final Reply_Notices _self;
  final $Res Function(Reply_Notices) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? notices = null,}) {
  return _then(Reply_Notices(
notices: null == notices ? _self._notices : notices // ignore: cast_nullable_to_non_nullable
as List<Notice>,
  ));
}


}

/// @nodoc


class Reply_Settings extends Reply {
  const Reply_Settings({required this.settings}): super._();
  

 final  Settings settings;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_SettingsCopyWith<Reply_Settings> get copyWith => _$Reply_SettingsCopyWithImpl<Reply_Settings>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Settings&&(identical(other.settings, settings) || other.settings == settings));
}


@override
int get hashCode => Object.hash(runtimeType,settings);

@override
String toString() {
  return 'Reply.settings(settings: $settings)';
}


}

/// @nodoc
abstract mixin class $Reply_SettingsCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_SettingsCopyWith(Reply_Settings value, $Res Function(Reply_Settings) _then) = _$Reply_SettingsCopyWithImpl;
@useResult
$Res call({
 Settings settings
});




}
/// @nodoc
class _$Reply_SettingsCopyWithImpl<$Res>
    implements $Reply_SettingsCopyWith<$Res> {
  _$Reply_SettingsCopyWithImpl(this._self, this._then);

  final Reply_Settings _self;
  final $Res Function(Reply_Settings) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? settings = null,}) {
  return _then(Reply_Settings(
settings: null == settings ? _self.settings : settings // ignore: cast_nullable_to_non_nullable
as Settings,
  ));
}


}

/// @nodoc


class Reply_Labels extends Reply {
  const Reply_Labels({required final  List<Label> labels}): _labels = labels,super._();
  

 final  List<Label> _labels;
 List<Label> get labels {
  if (_labels is EqualUnmodifiableListView) return _labels;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_labels);
}


/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_LabelsCopyWith<Reply_Labels> get copyWith => _$Reply_LabelsCopyWithImpl<Reply_Labels>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Labels&&const DeepCollectionEquality().equals(other._labels, _labels));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_labels));

@override
String toString() {
  return 'Reply.labels(labels: $labels)';
}


}

/// @nodoc
abstract mixin class $Reply_LabelsCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_LabelsCopyWith(Reply_Labels value, $Res Function(Reply_Labels) _then) = _$Reply_LabelsCopyWithImpl;
@useResult
$Res call({
 List<Label> labels
});




}
/// @nodoc
class _$Reply_LabelsCopyWithImpl<$Res>
    implements $Reply_LabelsCopyWith<$Res> {
  _$Reply_LabelsCopyWithImpl(this._self, this._then);

  final Reply_Labels _self;
  final $Res Function(Reply_Labels) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? labels = null,}) {
  return _then(Reply_Labels(
labels: null == labels ? _self._labels : labels // ignore: cast_nullable_to_non_nullable
as List<Label>,
  ));
}


}

/// @nodoc


class Reply_LabelsCarried extends Reply {
  const Reply_LabelsCarried({required final  List<CarriedLabel> labels}): _labels = labels,super._();
  

 final  List<CarriedLabel> _labels;
 List<CarriedLabel> get labels {
  if (_labels is EqualUnmodifiableListView) return _labels;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_labels);
}


/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_LabelsCarriedCopyWith<Reply_LabelsCarried> get copyWith => _$Reply_LabelsCarriedCopyWithImpl<Reply_LabelsCarried>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_LabelsCarried&&const DeepCollectionEquality().equals(other._labels, _labels));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_labels));

@override
String toString() {
  return 'Reply.labelsCarried(labels: $labels)';
}


}

/// @nodoc
abstract mixin class $Reply_LabelsCarriedCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_LabelsCarriedCopyWith(Reply_LabelsCarried value, $Res Function(Reply_LabelsCarried) _then) = _$Reply_LabelsCarriedCopyWithImpl;
@useResult
$Res call({
 List<CarriedLabel> labels
});




}
/// @nodoc
class _$Reply_LabelsCarriedCopyWithImpl<$Res>
    implements $Reply_LabelsCarriedCopyWith<$Res> {
  _$Reply_LabelsCarriedCopyWithImpl(this._self, this._then);

  final Reply_LabelsCarried _self;
  final $Res Function(Reply_LabelsCarried) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? labels = null,}) {
  return _then(Reply_LabelsCarried(
labels: null == labels ? _self._labels : labels // ignore: cast_nullable_to_non_nullable
as List<CarriedLabel>,
  ));
}


}

/// @nodoc


class Reply_LabelCreated extends Reply {
  const Reply_LabelCreated({required this.labelId}): super._();
  

 final  String labelId;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_LabelCreatedCopyWith<Reply_LabelCreated> get copyWith => _$Reply_LabelCreatedCopyWithImpl<Reply_LabelCreated>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_LabelCreated&&(identical(other.labelId, labelId) || other.labelId == labelId));
}


@override
int get hashCode => Object.hash(runtimeType,labelId);

@override
String toString() {
  return 'Reply.labelCreated(labelId: $labelId)';
}


}

/// @nodoc
abstract mixin class $Reply_LabelCreatedCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_LabelCreatedCopyWith(Reply_LabelCreated value, $Res Function(Reply_LabelCreated) _then) = _$Reply_LabelCreatedCopyWithImpl;
@useResult
$Res call({
 String labelId
});




}
/// @nodoc
class _$Reply_LabelCreatedCopyWithImpl<$Res>
    implements $Reply_LabelCreatedCopyWith<$Res> {
  _$Reply_LabelCreatedCopyWithImpl(this._self, this._then);

  final Reply_LabelCreated _self;
  final $Res Function(Reply_LabelCreated) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? labelId = null,}) {
  return _then(Reply_LabelCreated(
labelId: null == labelId ? _self.labelId : labelId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Reply_Devices extends Reply {
  const Reply_Devices({required final  List<Device> devices}): _devices = devices,super._();
  

 final  List<Device> _devices;
 List<Device> get devices {
  if (_devices is EqualUnmodifiableListView) return _devices;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_devices);
}


/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_DevicesCopyWith<Reply_Devices> get copyWith => _$Reply_DevicesCopyWithImpl<Reply_Devices>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Devices&&const DeepCollectionEquality().equals(other._devices, _devices));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_devices));

@override
String toString() {
  return 'Reply.devices(devices: $devices)';
}


}

/// @nodoc
abstract mixin class $Reply_DevicesCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_DevicesCopyWith(Reply_Devices value, $Res Function(Reply_Devices) _then) = _$Reply_DevicesCopyWithImpl;
@useResult
$Res call({
 List<Device> devices
});




}
/// @nodoc
class _$Reply_DevicesCopyWithImpl<$Res>
    implements $Reply_DevicesCopyWith<$Res> {
  _$Reply_DevicesCopyWithImpl(this._self, this._then);

  final Reply_Devices _self;
  final $Res Function(Reply_Devices) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? devices = null,}) {
  return _then(Reply_Devices(
devices: null == devices ? _self._devices : devices // ignore: cast_nullable_to_non_nullable
as List<Device>,
  ));
}


}

/// @nodoc
mixin _$UploadAnswer {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is UploadAnswer);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'UploadAnswer()';
}


}

/// @nodoc
class $UploadAnswerCopyWith<$Res>  {
$UploadAnswerCopyWith(UploadAnswer _, $Res Function(UploadAnswer) __);
}


/// Adds pattern-matching-related methods to [UploadAnswer].
extension UploadAnswerPatterns on UploadAnswer {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( UploadAnswer_Response value)?  response,TResult Function( UploadAnswer_NotConnected value)?  notConnected,TResult Function( UploadAnswer_BeforeHeaders value)?  beforeHeaders,TResult Function( UploadAnswer_AfterHeaders value)?  afterHeaders,required TResult orElse(),}){
final _that = this;
switch (_that) {
case UploadAnswer_Response() when response != null:
return response(_that);case UploadAnswer_NotConnected() when notConnected != null:
return notConnected(_that);case UploadAnswer_BeforeHeaders() when beforeHeaders != null:
return beforeHeaders(_that);case UploadAnswer_AfterHeaders() when afterHeaders != null:
return afterHeaders(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( UploadAnswer_Response value)  response,required TResult Function( UploadAnswer_NotConnected value)  notConnected,required TResult Function( UploadAnswer_BeforeHeaders value)  beforeHeaders,required TResult Function( UploadAnswer_AfterHeaders value)  afterHeaders,}){
final _that = this;
switch (_that) {
case UploadAnswer_Response():
return response(_that);case UploadAnswer_NotConnected():
return notConnected(_that);case UploadAnswer_BeforeHeaders():
return beforeHeaders(_that);case UploadAnswer_AfterHeaders():
return afterHeaders(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( UploadAnswer_Response value)?  response,TResult? Function( UploadAnswer_NotConnected value)?  notConnected,TResult? Function( UploadAnswer_BeforeHeaders value)?  beforeHeaders,TResult? Function( UploadAnswer_AfterHeaders value)?  afterHeaders,}){
final _that = this;
switch (_that) {
case UploadAnswer_Response() when response != null:
return response(_that);case UploadAnswer_NotConnected() when notConnected != null:
return notConnected(_that);case UploadAnswer_BeforeHeaders() when beforeHeaders != null:
return beforeHeaders(_that);case UploadAnswer_AfterHeaders() when afterHeaders != null:
return afterHeaders(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( int status,  Uint8List body)?  response,TResult Function()?  notConnected,TResult Function()?  beforeHeaders,TResult Function()?  afterHeaders,required TResult orElse(),}) {final _that = this;
switch (_that) {
case UploadAnswer_Response() when response != null:
return response(_that.status,_that.body);case UploadAnswer_NotConnected() when notConnected != null:
return notConnected();case UploadAnswer_BeforeHeaders() when beforeHeaders != null:
return beforeHeaders();case UploadAnswer_AfterHeaders() when afterHeaders != null:
return afterHeaders();case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( int status,  Uint8List body)  response,required TResult Function()  notConnected,required TResult Function()  beforeHeaders,required TResult Function()  afterHeaders,}) {final _that = this;
switch (_that) {
case UploadAnswer_Response():
return response(_that.status,_that.body);case UploadAnswer_NotConnected():
return notConnected();case UploadAnswer_BeforeHeaders():
return beforeHeaders();case UploadAnswer_AfterHeaders():
return afterHeaders();}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( int status,  Uint8List body)?  response,TResult? Function()?  notConnected,TResult? Function()?  beforeHeaders,TResult? Function()?  afterHeaders,}) {final _that = this;
switch (_that) {
case UploadAnswer_Response() when response != null:
return response(_that.status,_that.body);case UploadAnswer_NotConnected() when notConnected != null:
return notConnected();case UploadAnswer_BeforeHeaders() when beforeHeaders != null:
return beforeHeaders();case UploadAnswer_AfterHeaders() when afterHeaders != null:
return afterHeaders();case _:
  return null;

}
}

}

/// @nodoc


class UploadAnswer_Response extends UploadAnswer {
  const UploadAnswer_Response({required this.status, required this.body}): super._();
  

 final  int status;
 final  Uint8List body;

/// Create a copy of UploadAnswer
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$UploadAnswer_ResponseCopyWith<UploadAnswer_Response> get copyWith => _$UploadAnswer_ResponseCopyWithImpl<UploadAnswer_Response>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is UploadAnswer_Response&&(identical(other.status, status) || other.status == status)&&const DeepCollectionEquality().equals(other.body, body));
}


@override
int get hashCode => Object.hash(runtimeType,status,const DeepCollectionEquality().hash(body));

@override
String toString() {
  return 'UploadAnswer.response(status: $status, body: $body)';
}


}

/// @nodoc
abstract mixin class $UploadAnswer_ResponseCopyWith<$Res> implements $UploadAnswerCopyWith<$Res> {
  factory $UploadAnswer_ResponseCopyWith(UploadAnswer_Response value, $Res Function(UploadAnswer_Response) _then) = _$UploadAnswer_ResponseCopyWithImpl;
@useResult
$Res call({
 int status, Uint8List body
});




}
/// @nodoc
class _$UploadAnswer_ResponseCopyWithImpl<$Res>
    implements $UploadAnswer_ResponseCopyWith<$Res> {
  _$UploadAnswer_ResponseCopyWithImpl(this._self, this._then);

  final UploadAnswer_Response _self;
  final $Res Function(UploadAnswer_Response) _then;

/// Create a copy of UploadAnswer
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? status = null,Object? body = null,}) {
  return _then(UploadAnswer_Response(
status: null == status ? _self.status : status // ignore: cast_nullable_to_non_nullable
as int,body: null == body ? _self.body : body // ignore: cast_nullable_to_non_nullable
as Uint8List,
  ));
}


}

/// @nodoc


class UploadAnswer_NotConnected extends UploadAnswer {
  const UploadAnswer_NotConnected(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is UploadAnswer_NotConnected);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'UploadAnswer.notConnected()';
}


}




/// @nodoc


class UploadAnswer_BeforeHeaders extends UploadAnswer {
  const UploadAnswer_BeforeHeaders(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is UploadAnswer_BeforeHeaders);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'UploadAnswer.beforeHeaders()';
}


}




/// @nodoc


class UploadAnswer_AfterHeaders extends UploadAnswer {
  const UploadAnswer_AfterHeaders(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is UploadAnswer_AfterHeaders);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'UploadAnswer.afterHeaders()';
}


}




/// @nodoc
mixin _$UploadMover {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is UploadMover);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'UploadMover()';
}


}

/// @nodoc
class $UploadMoverCopyWith<$Res>  {
$UploadMoverCopyWith(UploadMover _, $Res Function(UploadMover) __);
}


/// Adds pattern-matching-related methods to [UploadMover].
extension UploadMoverPatterns on UploadMover {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( UploadMover_Core value)?  core,TResult Function( UploadMover_Shell value)?  shell,required TResult orElse(),}){
final _that = this;
switch (_that) {
case UploadMover_Core() when core != null:
return core(_that);case UploadMover_Shell() when shell != null:
return shell(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( UploadMover_Core value)  core,required TResult Function( UploadMover_Shell value)  shell,}){
final _that = this;
switch (_that) {
case UploadMover_Core():
return core(_that);case UploadMover_Shell():
return shell(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( UploadMover_Core value)?  core,TResult? Function( UploadMover_Shell value)?  shell,}){
final _that = this;
switch (_that) {
case UploadMover_Core() when core != null:
return core(_that);case UploadMover_Shell() when shell != null:
return shell(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  core,TResult Function( String directory)?  shell,required TResult orElse(),}) {final _that = this;
switch (_that) {
case UploadMover_Core() when core != null:
return core();case UploadMover_Shell() when shell != null:
return shell(_that.directory);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  core,required TResult Function( String directory)  shell,}) {final _that = this;
switch (_that) {
case UploadMover_Core():
return core();case UploadMover_Shell():
return shell(_that.directory);}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  core,TResult? Function( String directory)?  shell,}) {final _that = this;
switch (_that) {
case UploadMover_Core() when core != null:
return core();case UploadMover_Shell() when shell != null:
return shell(_that.directory);case _:
  return null;

}
}

}

/// @nodoc


class UploadMover_Core extends UploadMover {
  const UploadMover_Core(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is UploadMover_Core);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'UploadMover.core()';
}


}




/// @nodoc


class UploadMover_Shell extends UploadMover {
  const UploadMover_Shell({required this.directory}): super._();
  

 final  String directory;

/// Create a copy of UploadMover
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$UploadMover_ShellCopyWith<UploadMover_Shell> get copyWith => _$UploadMover_ShellCopyWithImpl<UploadMover_Shell>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is UploadMover_Shell&&(identical(other.directory, directory) || other.directory == directory));
}


@override
int get hashCode => Object.hash(runtimeType,directory);

@override
String toString() {
  return 'UploadMover.shell(directory: $directory)';
}


}

/// @nodoc
abstract mixin class $UploadMover_ShellCopyWith<$Res> implements $UploadMoverCopyWith<$Res> {
  factory $UploadMover_ShellCopyWith(UploadMover_Shell value, $Res Function(UploadMover_Shell) _then) = _$UploadMover_ShellCopyWithImpl;
@useResult
$Res call({
 String directory
});




}
/// @nodoc
class _$UploadMover_ShellCopyWithImpl<$Res>
    implements $UploadMover_ShellCopyWith<$Res> {
  _$UploadMover_ShellCopyWithImpl(this._self, this._then);

  final UploadMover_Shell _self;
  final $Res Function(UploadMover_Shell) _then;

/// Create a copy of UploadMover
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? directory = null,}) {
  return _then(UploadMover_Shell(
directory: null == directory ? _self.directory : directory // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc
mixin _$ViewFilter {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is ViewFilter);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'ViewFilter()';
}


}

/// @nodoc
class $ViewFilterCopyWith<$Res>  {
$ViewFilterCopyWith(ViewFilter _, $Res Function(ViewFilter) __);
}


/// Adds pattern-matching-related methods to [ViewFilter].
extension ViewFilterPatterns on ViewFilter {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( ViewFilter_Notes value)?  notes,TResult Function( ViewFilter_Archive value)?  archive,TResult Function( ViewFilter_Label value)?  label,TResult Function( ViewFilter_Trash value)?  trash,required TResult orElse(),}){
final _that = this;
switch (_that) {
case ViewFilter_Notes() when notes != null:
return notes(_that);case ViewFilter_Archive() when archive != null:
return archive(_that);case ViewFilter_Label() when label != null:
return label(_that);case ViewFilter_Trash() when trash != null:
return trash(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( ViewFilter_Notes value)  notes,required TResult Function( ViewFilter_Archive value)  archive,required TResult Function( ViewFilter_Label value)  label,required TResult Function( ViewFilter_Trash value)  trash,}){
final _that = this;
switch (_that) {
case ViewFilter_Notes():
return notes(_that);case ViewFilter_Archive():
return archive(_that);case ViewFilter_Label():
return label(_that);case ViewFilter_Trash():
return trash(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( ViewFilter_Notes value)?  notes,TResult? Function( ViewFilter_Archive value)?  archive,TResult? Function( ViewFilter_Label value)?  label,TResult? Function( ViewFilter_Trash value)?  trash,}){
final _that = this;
switch (_that) {
case ViewFilter_Notes() when notes != null:
return notes(_that);case ViewFilter_Archive() when archive != null:
return archive(_that);case ViewFilter_Label() when label != null:
return label(_that);case ViewFilter_Trash() when trash != null:
return trash(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  notes,TResult Function()?  archive,TResult Function( String labelId)?  label,TResult Function()?  trash,required TResult orElse(),}) {final _that = this;
switch (_that) {
case ViewFilter_Notes() when notes != null:
return notes();case ViewFilter_Archive() when archive != null:
return archive();case ViewFilter_Label() when label != null:
return label(_that.labelId);case ViewFilter_Trash() when trash != null:
return trash();case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  notes,required TResult Function()  archive,required TResult Function( String labelId)  label,required TResult Function()  trash,}) {final _that = this;
switch (_that) {
case ViewFilter_Notes():
return notes();case ViewFilter_Archive():
return archive();case ViewFilter_Label():
return label(_that.labelId);case ViewFilter_Trash():
return trash();}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  notes,TResult? Function()?  archive,TResult? Function( String labelId)?  label,TResult? Function()?  trash,}) {final _that = this;
switch (_that) {
case ViewFilter_Notes() when notes != null:
return notes();case ViewFilter_Archive() when archive != null:
return archive();case ViewFilter_Label() when label != null:
return label(_that.labelId);case ViewFilter_Trash() when trash != null:
return trash();case _:
  return null;

}
}

}

/// @nodoc


class ViewFilter_Notes extends ViewFilter {
  const ViewFilter_Notes(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is ViewFilter_Notes);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'ViewFilter.notes()';
}


}




/// @nodoc


class ViewFilter_Archive extends ViewFilter {
  const ViewFilter_Archive(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is ViewFilter_Archive);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'ViewFilter.archive()';
}


}




/// @nodoc


class ViewFilter_Label extends ViewFilter {
  const ViewFilter_Label({required this.labelId}): super._();
  

 final  String labelId;

/// Create a copy of ViewFilter
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ViewFilter_LabelCopyWith<ViewFilter_Label> get copyWith => _$ViewFilter_LabelCopyWithImpl<ViewFilter_Label>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is ViewFilter_Label&&(identical(other.labelId, labelId) || other.labelId == labelId));
}


@override
int get hashCode => Object.hash(runtimeType,labelId);

@override
String toString() {
  return 'ViewFilter.label(labelId: $labelId)';
}


}

/// @nodoc
abstract mixin class $ViewFilter_LabelCopyWith<$Res> implements $ViewFilterCopyWith<$Res> {
  factory $ViewFilter_LabelCopyWith(ViewFilter_Label value, $Res Function(ViewFilter_Label) _then) = _$ViewFilter_LabelCopyWithImpl;
@useResult
$Res call({
 String labelId
});




}
/// @nodoc
class _$ViewFilter_LabelCopyWithImpl<$Res>
    implements $ViewFilter_LabelCopyWith<$Res> {
  _$ViewFilter_LabelCopyWithImpl(this._self, this._then);

  final ViewFilter_Label _self;
  final $Res Function(ViewFilter_Label) _then;

/// Create a copy of ViewFilter
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? labelId = null,}) {
  return _then(ViewFilter_Label(
labelId: null == labelId ? _self.labelId : labelId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class ViewFilter_Trash extends ViewFilter {
  const ViewFilter_Trash(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is ViewFilter_Trash);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'ViewFilter.trash()';
}


}




/// @nodoc
mixin _$ViewSort {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is ViewSort);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'ViewSort()';
}


}

/// @nodoc
class $ViewSortCopyWith<$Res>  {
$ViewSortCopyWith(ViewSort _, $Res Function(ViewSort) __);
}


/// Adds pattern-matching-related methods to [ViewSort].
extension ViewSortPatterns on ViewSort {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( ViewSort_Manual value)?  manual,TResult Function( ViewSort_LastEdited value)?  lastEdited,TResult Function( ViewSort_DateCreated value)?  dateCreated,TResult Function( ViewSort_Title value)?  title,required TResult orElse(),}){
final _that = this;
switch (_that) {
case ViewSort_Manual() when manual != null:
return manual(_that);case ViewSort_LastEdited() when lastEdited != null:
return lastEdited(_that);case ViewSort_DateCreated() when dateCreated != null:
return dateCreated(_that);case ViewSort_Title() when title != null:
return title(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( ViewSort_Manual value)  manual,required TResult Function( ViewSort_LastEdited value)  lastEdited,required TResult Function( ViewSort_DateCreated value)  dateCreated,required TResult Function( ViewSort_Title value)  title,}){
final _that = this;
switch (_that) {
case ViewSort_Manual():
return manual(_that);case ViewSort_LastEdited():
return lastEdited(_that);case ViewSort_DateCreated():
return dateCreated(_that);case ViewSort_Title():
return title(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( ViewSort_Manual value)?  manual,TResult? Function( ViewSort_LastEdited value)?  lastEdited,TResult? Function( ViewSort_DateCreated value)?  dateCreated,TResult? Function( ViewSort_Title value)?  title,}){
final _that = this;
switch (_that) {
case ViewSort_Manual() when manual != null:
return manual(_that);case ViewSort_LastEdited() when lastEdited != null:
return lastEdited(_that);case ViewSort_DateCreated() when dateCreated != null:
return dateCreated(_that);case ViewSort_Title() when title != null:
return title(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  manual,TResult Function( bool oldestFirst)?  lastEdited,TResult Function( bool oldestFirst)?  dateCreated,TResult Function( bool zToA)?  title,required TResult orElse(),}) {final _that = this;
switch (_that) {
case ViewSort_Manual() when manual != null:
return manual();case ViewSort_LastEdited() when lastEdited != null:
return lastEdited(_that.oldestFirst);case ViewSort_DateCreated() when dateCreated != null:
return dateCreated(_that.oldestFirst);case ViewSort_Title() when title != null:
return title(_that.zToA);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  manual,required TResult Function( bool oldestFirst)  lastEdited,required TResult Function( bool oldestFirst)  dateCreated,required TResult Function( bool zToA)  title,}) {final _that = this;
switch (_that) {
case ViewSort_Manual():
return manual();case ViewSort_LastEdited():
return lastEdited(_that.oldestFirst);case ViewSort_DateCreated():
return dateCreated(_that.oldestFirst);case ViewSort_Title():
return title(_that.zToA);}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  manual,TResult? Function( bool oldestFirst)?  lastEdited,TResult? Function( bool oldestFirst)?  dateCreated,TResult? Function( bool zToA)?  title,}) {final _that = this;
switch (_that) {
case ViewSort_Manual() when manual != null:
return manual();case ViewSort_LastEdited() when lastEdited != null:
return lastEdited(_that.oldestFirst);case ViewSort_DateCreated() when dateCreated != null:
return dateCreated(_that.oldestFirst);case ViewSort_Title() when title != null:
return title(_that.zToA);case _:
  return null;

}
}

}

/// @nodoc


class ViewSort_Manual extends ViewSort {
  const ViewSort_Manual(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is ViewSort_Manual);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'ViewSort.manual()';
}


}




/// @nodoc


class ViewSort_LastEdited extends ViewSort {
  const ViewSort_LastEdited({required this.oldestFirst}): super._();
  

 final  bool oldestFirst;

/// Create a copy of ViewSort
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ViewSort_LastEditedCopyWith<ViewSort_LastEdited> get copyWith => _$ViewSort_LastEditedCopyWithImpl<ViewSort_LastEdited>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is ViewSort_LastEdited&&(identical(other.oldestFirst, oldestFirst) || other.oldestFirst == oldestFirst));
}


@override
int get hashCode => Object.hash(runtimeType,oldestFirst);

@override
String toString() {
  return 'ViewSort.lastEdited(oldestFirst: $oldestFirst)';
}


}

/// @nodoc
abstract mixin class $ViewSort_LastEditedCopyWith<$Res> implements $ViewSortCopyWith<$Res> {
  factory $ViewSort_LastEditedCopyWith(ViewSort_LastEdited value, $Res Function(ViewSort_LastEdited) _then) = _$ViewSort_LastEditedCopyWithImpl;
@useResult
$Res call({
 bool oldestFirst
});




}
/// @nodoc
class _$ViewSort_LastEditedCopyWithImpl<$Res>
    implements $ViewSort_LastEditedCopyWith<$Res> {
  _$ViewSort_LastEditedCopyWithImpl(this._self, this._then);

  final ViewSort_LastEdited _self;
  final $Res Function(ViewSort_LastEdited) _then;

/// Create a copy of ViewSort
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? oldestFirst = null,}) {
  return _then(ViewSort_LastEdited(
oldestFirst: null == oldestFirst ? _self.oldestFirst : oldestFirst // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class ViewSort_DateCreated extends ViewSort {
  const ViewSort_DateCreated({required this.oldestFirst}): super._();
  

 final  bool oldestFirst;

/// Create a copy of ViewSort
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ViewSort_DateCreatedCopyWith<ViewSort_DateCreated> get copyWith => _$ViewSort_DateCreatedCopyWithImpl<ViewSort_DateCreated>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is ViewSort_DateCreated&&(identical(other.oldestFirst, oldestFirst) || other.oldestFirst == oldestFirst));
}


@override
int get hashCode => Object.hash(runtimeType,oldestFirst);

@override
String toString() {
  return 'ViewSort.dateCreated(oldestFirst: $oldestFirst)';
}


}

/// @nodoc
abstract mixin class $ViewSort_DateCreatedCopyWith<$Res> implements $ViewSortCopyWith<$Res> {
  factory $ViewSort_DateCreatedCopyWith(ViewSort_DateCreated value, $Res Function(ViewSort_DateCreated) _then) = _$ViewSort_DateCreatedCopyWithImpl;
@useResult
$Res call({
 bool oldestFirst
});




}
/// @nodoc
class _$ViewSort_DateCreatedCopyWithImpl<$Res>
    implements $ViewSort_DateCreatedCopyWith<$Res> {
  _$ViewSort_DateCreatedCopyWithImpl(this._self, this._then);

  final ViewSort_DateCreated _self;
  final $Res Function(ViewSort_DateCreated) _then;

/// Create a copy of ViewSort
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? oldestFirst = null,}) {
  return _then(ViewSort_DateCreated(
oldestFirst: null == oldestFirst ? _self.oldestFirst : oldestFirst // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class ViewSort_Title extends ViewSort {
  const ViewSort_Title({required this.zToA}): super._();
  

 final  bool zToA;

/// Create a copy of ViewSort
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ViewSort_TitleCopyWith<ViewSort_Title> get copyWith => _$ViewSort_TitleCopyWithImpl<ViewSort_Title>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is ViewSort_Title&&(identical(other.zToA, zToA) || other.zToA == zToA));
}


@override
int get hashCode => Object.hash(runtimeType,zToA);

@override
String toString() {
  return 'ViewSort.title(zToA: $zToA)';
}


}

/// @nodoc
abstract mixin class $ViewSort_TitleCopyWith<$Res> implements $ViewSortCopyWith<$Res> {
  factory $ViewSort_TitleCopyWith(ViewSort_Title value, $Res Function(ViewSort_Title) _then) = _$ViewSort_TitleCopyWithImpl;
@useResult
$Res call({
 bool zToA
});




}
/// @nodoc
class _$ViewSort_TitleCopyWithImpl<$Res>
    implements $ViewSort_TitleCopyWith<$Res> {
  _$ViewSort_TitleCopyWithImpl(this._self, this._then);

  final ViewSort_Title _self;
  final $Res Function(ViewSort_Title) _then;

/// Create a copy of ViewSort
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? zToA = null,}) {
  return _then(ViewSort_Title(
zToA: null == zToA ? _self.zToA : zToA // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

// dart format on
