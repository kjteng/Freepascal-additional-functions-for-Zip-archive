unit u_zip32;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Zipper, StrUtils;

type
  TZipMemoryEntry = record
    FileName: string;
    Stream: TMemoryStream;
  end;

  TUZip32= Class(TUnzipper) // subclass of TUnzipper with Extract2Stream function
  private
    Fms: TMemoryStream;
    procedure OpStream(Sender: TObject; var AStream: TStream;
                     AItem: TFullZipFileEntry);
    procedure ClStream(Sender: TObject; var AStream: TStream;
                     AItem: TFullZipFileEntry);
  public
    constructor Create;
    destructor Destroy; override;
    function Extract2Stream(id: string): TMemoryStream;
  end;


procedure UpdateZip(const SrcZipFile: string; const rmvlist: array of string); overload;
// update remove items (specified in rmvlist) from zip archive

procedure UpdateZip(const SrcZipFile: string;
                                  const rmvlist: array of string;
                                  const newItem: TZipMemoryEntry;
                                  pw: longint = $ABCD);  overload;
// update remove items (specified in rmvlist) from zip archive, and
// append newItem (from memoryStream) to zip archive


function ZipItemNames(Stream: TStream): string;  //return archive file ID of a zipsteam as csv
function ZipItemNames(ZipNam: TFilename): string; //return archive file ID of a zipfile  as csv

procedure XorStream(AStream: TMemoryStream; key: longint = $ABCD);
// simple encryption for a stream,
//  To encrypt: call xorStream before  Zipper.Entries.AddFileEntry(()
//  To decrypt: call Tuzip32.Extract2Stream  then xorStream  that output stream

implementation

const
  SIG_LOCAL_FILE_HEADER  = $04034B50;
  SIG_CENTRAL_DIR        = $02014B50;
  SIG_END_OF_CENTRAL     = $06054B50;
  SIG_DATA_DESCRIPTOR    = $08074B50;
  SIG_ZIP64_EOCD         = $06064B50;
  SIG_ZIP64_EOCD_LOCATOR = $07064B50;
  TAG_ZIP64_EXTRA        = $0001;

type
  TLocalFileHeader = packed record
    Signature: UInt32;
    VersionNeeded: UInt16;
    Flags: UInt16;
    CompressionMethod: UInt16;
    LastModTime: UInt16;
    LastModDate: UInt16;
    CRC32: UInt32;
    CompressedSize: UInt32;
    UncompressedSize: UInt32;
    FileNameLength: UInt16;
    ExtraFieldLength: UInt16;
  end;

  TCentralDirHeader = packed record
    Signature: UInt32;
    VersionMadeBy: UInt16;
    VersionNeeded: UInt16;
    Flags: UInt16;
    CompressionMethod: UInt16;
    LastModTime: UInt16;
    LastModDate: UInt16;
    CRC32: UInt32;
    CompressedSize: UInt32;
    UncompressedSize: UInt32;
    FileNameLength: UInt16;
    ExtraFieldLength: UInt16;
    FileCommentLength: UInt16;
    DiskNumberStart: UInt16;
    InternalAttrs: UInt16;
    ExternalAttrs: UInt32;
    LocalHeaderOffset: UInt32;
  end;

  TEndOfCentralDir = packed record
    Signature: UInt32;
    DiskNumber: UInt16;
    DiskWithCentralDir: UInt16;
    EntriesOnDisk: UInt16;
    TotalEntries: UInt16;
    CentralDirSize: UInt32;
    CentralDirOffset: UInt32;
    CommentLength: UInt16;
  end;

  TZip64EOCDLocator = packed record
    Signature: UInt32;
    DiskWithZip64EOCD: UInt32;
    Zip64EOCDOffset: UInt64;
    TotalDisks: UInt32;
  end;

  TZip64EOCD = packed record
    Signature: UInt32;
    RecordSize: UInt64;
    VersionMadeBy: UInt16;
    VersionNeeded: UInt16;
    DiskNumber: UInt32;
    DiskWithCentralDir: UInt32;
    EntriesOnDisk: UInt64;
    TotalEntries: UInt64;
    CentralDirSize: UInt64;
    CentralDirOffset: UInt64;
  end;

  TCopiedEntry = record
    CDHeader: TCentralDirHeader;
    FileName: RawByteString;
    ExtraField: TBytes;
    FileComment: RawByteString;
    TrueUncompressedSize: UInt64;
    TrueCompressedSize: UInt64;
    TrueLocalOffset: UInt64;
    TrueDiskStart: UInt32;
    IsZip64Entry: Boolean;
  end;

  TCopiedEntryArray = array of TCopiedEntry;

constructor TUZip32.Create;
begin
  inherited Create;
  // set up necessary events during construction
  Self.OnCreateStream := @OpStream;
  Self.OnDoneStream := @ClStream;
end;

destructor TUZip32.Destroy;
begin
  Fms.Free;
  Fms := nil;
  inherited Destroy;
end;

procedure TUZip32.OpStream(Sender: TObject; var AStream: TStream;
                 AItem: TFullZipFileEntry);
begin
  if Fms = nil then
    Fms := TMemoryStream.Create
  else
    Fms.Clear;
  AStream := Fms;
end;

procedure TUZip32.ClStream(Sender: TObject; var AStream: TStream;
                 AItem: TFullZipFileEntry);
begin
  {  if Fms = nil then
    Fms := TMemoryStream.Create;
  AStream.Position:=0;
  Fms.CopyFrom(AStream, AStream.Size);
  Astream.Free;}
  Fms.Position := 0;
end;

function TUZip32.Extract2Stream(id: string): TMemoryStream;
begin
  Self.unzipFile(id);
  result := Fms;
  if result <> nil then
    result.Position := 0;
  // return stream need not be freed manually because it is owned by TUzip 32
end;


function NormalizePath(const S: string): string;
begin
  Result := StringReplace(S, '\', '/', [rfReplaceAll]);
end;

function KeepFile(const fnam, xnam: string; const rmvlist: array of string): Boolean;
var tx,  NormEntry: string;
begin
  Result := True;
  NormEntry := NormalizePath(fnam);
  if NormEntry = NormalizePath(xnam) then
    Exit(False);
  for tx in rmvlist do
    begin
      if SameText(NormEntry, NormalizePath(tx)) then
        Exit(False);
    end;
end;


function FindCentralDirectory(Stream: TStream; out TotalEntries,
                              CentralDirOffset: UInt64): Boolean;
var SearchStart, PosIdx, EOCDPos: Int64;
  Sig: UInt32;
  EOCD: TEndOfCentralDir;
  Locator: TZip64EOCDLocator;
  Z64EOCD: TZip64EOCD;
begin
  Result := False;
  if Stream.Size < SizeOf(TEndOfCentralDir) then
    Exit;

  SearchStart := Stream.Size - SizeOf(TEndOfCentralDir) - 65535;
  if SearchStart < 0 then
    SearchStart := 0;

  EOCDPos := -1;
  PosIdx := Stream.Size - SizeOf(TEndOfCentralDir);
  while PosIdx >= SearchStart do
    begin
      Stream.Position := PosIdx;
      Stream.ReadBuffer(Sig, SizeOf(Sig));
      if Sig = SIG_END_OF_CENTRAL then
      begin
        EOCDPos := PosIdx;
        Stream.Position := PosIdx;
        Stream.ReadBuffer(EOCD, SizeOf(EOCD));
        Break;
      end;
      Dec(PosIdx);
    end;

  if EOCDPos < 0 then
    Exit;

  TotalEntries := EOCD.TotalEntries;
  CentralDirOffset := EOCD.CentralDirOffset;

  // Check for ZIP64 EOCD Locator immediately preceding standard EOCD
  if EOCDPos >= SizeOf(TZip64EOCDLocator) then
    begin
      Stream.Position := EOCDPos - SizeOf(TZip64EOCDLocator);
      Stream.ReadBuffer(Locator, SizeOf(Locator));
      if Locator.Signature = SIG_ZIP64_EOCD_LOCATOR then
        begin
          Stream.Position := Locator.Zip64EOCDOffset;
          Stream.ReadBuffer(Z64EOCD, SizeOf(Z64EOCD));
          if Z64EOCD.Signature <> SIG_ZIP64_EOCD then
            raise Exception.Create('Corrupt ZIP64 End of Central Directory record.');

          TotalEntries := Z64EOCD.TotalEntries;
          CentralDirOffset := Z64EOCD.CentralDirOffset;
        end;
    end;

  Result := True;
end;

procedure ParseZip64CentralExtra(var Entry: TCopiedEntry);
var Idx, BlockEnd, DataPos: Integer;
    Tag, BlockSize: UInt16;
begin
  Entry.TrueUncompressedSize := Entry.CDHeader.UncompressedSize;
  Entry.TrueCompressedSize := Entry.CDHeader.CompressedSize;
  Entry.TrueLocalOffset := Entry.CDHeader.LocalHeaderOffset;
  Entry.TrueDiskStart := Entry.CDHeader.DiskNumberStart;
  Entry.IsZip64Entry := (Entry.CDHeader.VersionNeeded >= 45);

  Idx := 0;
  while Idx + 4 <= Length(Entry.ExtraField) do
    begin
      Move(Entry.ExtraField[Idx], Tag, 2);
      Move(Entry.ExtraField[Idx + 2], BlockSize, 2);
      BlockEnd := Idx + 4 + BlockSize;
      if BlockEnd > Length(Entry.ExtraField) then
        Break;

      if Tag = TAG_ZIP64_EXTRA then
        begin
          Entry.IsZip64Entry := True;
          DataPos := Idx + 4;

          // Fields appear in strict order ONLY if their 32-bit/16-bit counterparts are max ($FF...)
          if (Entry.CDHeader.UncompressedSize = $FFFFFFFF) and (DataPos + 8 <= BlockEnd) then
            begin
              Move(Entry.ExtraField[DataPos], Entry.TrueUncompressedSize, 8);
              Inc(DataPos, 8);
            end;
          if (Entry.CDHeader.CompressedSize = $FFFFFFFF) and (DataPos + 8 <= BlockEnd) then
            begin
              Move(Entry.ExtraField[DataPos], Entry.TrueCompressedSize, 8);
              Inc(DataPos, 8);
            end;
          if (Entry.CDHeader.LocalHeaderOffset = $FFFFFFFF) and (DataPos + 8 <= BlockEnd) then
            begin
              Move(Entry.ExtraField[DataPos], Entry.TrueLocalOffset, 8);
              Inc(DataPos, 8);
            end;
          if (Entry.CDHeader.DiskNumberStart = $FFFF) and (DataPos + 4 <= BlockEnd) then
            begin
              Move(Entry.ExtraField[DataPos], Entry.TrueDiskStart, 4);
            end;
          Break;
        end;

      Idx := BlockEnd;
    end;
end;

procedure RebuildCentralExtraForOutput(var Entry: TCopiedEntry);
var CleanedExtra, Z64Block: TBytes;
    Idx, BlockEnd, Z64Len: Integer;
    Tag, BlockSize, Z64PayloadSize: UInt16;
    NeedUncomp, NeedComp, NeedOffset, NeedDisk: Boolean;
    WritePos: Integer;
begin
  // Strip any existing $0001 tag from ExtraField first
  SetLength(CleanedExtra, 0);
  Idx := 0;
  while Idx + 4 <= Length(Entry.ExtraField) do
    begin
      Move(Entry.ExtraField[Idx], Tag, 2);
      Move(Entry.ExtraField[Idx + 2], BlockSize, 2);
      BlockEnd := Idx + 4 + BlockSize;
      if BlockEnd > Length(Entry.ExtraField) then
        Break;

      if Tag <> TAG_ZIP64_EXTRA then
        begin
          WritePos := Length(CleanedExtra);
          SetLength(CleanedExtra, WritePos + 4 + BlockSize);
          Move(Entry.ExtraField[Idx], CleanedExtra[WritePos], 4 + BlockSize);
        end;
      Idx := BlockEnd;
    end;

  NeedUncomp := (Entry.TrueUncompressedSize >= $FFFFFFFF) or (Entry.CDHeader.UncompressedSize = $FFFFFFFF);
  NeedComp   := (Entry.TrueCompressedSize >= $FFFFFFFF) or (Entry.CDHeader.CompressedSize = $FFFFFFFF);
  NeedOffset := (Entry.TrueLocalOffset >= $FFFFFFFF);
  NeedDisk   := (Entry.TrueDiskStart >= $FFFF);

  if not (NeedUncomp or NeedComp or NeedOffset or NeedDisk) then
    begin
      Entry.CDHeader.UncompressedSize := UInt32(Entry.TrueUncompressedSize);
      Entry.CDHeader.CompressedSize := UInt32(Entry.TrueCompressedSize);
      Entry.CDHeader.LocalHeaderOffset := UInt32(Entry.TrueLocalOffset);
      Entry.CDHeader.DiskNumberStart := UInt16(Entry.TrueDiskStart);
      Entry.ExtraField := CleanedExtra;
      Entry.CDHeader.ExtraFieldLength := UInt16(Length(CleanedExtra));
      Exit;
    end;

  // Build new $0001 ZIP64 extra block
  Z64PayloadSize := 0;
  if NeedUncomp then Inc(Z64PayloadSize, 8);
  if NeedComp   then Inc(Z64PayloadSize, 8);
  if NeedOffset then Inc(Z64PayloadSize, 8);
  if NeedDisk   then Inc(Z64PayloadSize, 4);

  Z64Len := 4 + Z64PayloadSize;
  SetLength(Z64Block, Z64Len);
  Tag := TAG_ZIP64_EXTRA;
  Move(Tag, Z64Block[0], 2);
  Move(Z64PayloadSize, Z64Block[2], 2);
  WritePos := 4;

  if NeedUncomp then
    begin
      Entry.CDHeader.UncompressedSize := $FFFFFFFF;
      Move(Entry.TrueUncompressedSize, Z64Block[WritePos], 8);
      Inc(WritePos, 8);
    end
  else
    Entry.CDHeader.UncompressedSize := UInt32(Entry.TrueUncompressedSize);

  if NeedComp then
    begin
      Entry.CDHeader.CompressedSize := $FFFFFFFF;
      Move(Entry.TrueCompressedSize, Z64Block[WritePos], 8);
      Inc(WritePos, 8);
    end
  else
    Entry.CDHeader.CompressedSize := UInt32(Entry.TrueCompressedSize);

  if NeedOffset then
    begin
      Entry.CDHeader.LocalHeaderOffset := $FFFFFFFF;
      Move(Entry.TrueLocalOffset, Z64Block[WritePos], 8);
      Inc(WritePos, 8);
    end
  else
    Entry.CDHeader.LocalHeaderOffset := UInt32(Entry.TrueLocalOffset);

  if NeedDisk then
    begin
      Entry.CDHeader.DiskNumberStart := $FFFF;
      Move(Entry.TrueDiskStart, Z64Block[WritePos], 4);
    end
  else
    Entry.CDHeader.DiskNumberStart := UInt16(Entry.TrueDiskStart);

  if Entry.CDHeader.VersionNeeded < 45 then
    Entry.CDHeader.VersionNeeded := 45;

  SetLength(Entry.ExtraField, Length(CleanedExtra) + Z64Len);
  if Length(CleanedExtra) > 0 then
    Move(CleanedExtra[0], Entry.ExtraField[0], Length(CleanedExtra));
  Move(Z64Block[0], Entry.ExtraField[Length(CleanedExtra)], Z64Len);
  Entry.CDHeader.ExtraFieldLength := UInt16(Length(Entry.ExtraField));
end;

function HasZip64LocalExtra(Stream: TStream; ExtraFieldLen: UInt16): Boolean;
var Buf: TBytes;
    Idx, BlockEnd: Integer;
    Tag, BlockSize: UInt16;
begin
  Result := False;
  if ExtraFieldLen < 4 then
    Exit;
  SetLength(Buf, ExtraFieldLen);
  Stream.ReadBuffer(Buf[0], ExtraFieldLen);
  Idx := 0;
  while Idx + 4 <= ExtraFieldLen do
    begin
      Move(Buf[Idx], Tag, 2);
      Move(Buf[Idx + 2], BlockSize, 2);
      BlockEnd := Idx + 4 + BlockSize;
      if BlockEnd > ExtraFieldLen then
        Break;
      if Tag = TAG_ZIP64_EXTRA then
        Exit(True);
      Idx := BlockEnd;
    end;
end;

procedure AppendRawEntriesFromStream(Src: TStream; Dst: TStream;
                                     var KeptEntries: TCopiedEntryArray;
                                     var KeptCount: Integer;
                                     const rmvlist: array of string;
                                     const newItem: TZipMemoryEntry);
var TotalEntries, CentralDirOffset, ii: UInt64;
    Entry: TCopiedEntry;
    LFH: TLocalFileHeader;
    NextCDPos, NewLocalOffset, RawBlockSize: Int64;
    DataDescSig: UInt32;
    LocalIsZip64: Boolean;
begin
  if not FindCentralDirectory(Src, TotalEntries, CentralDirOffset) then
    raise Exception.Create('Invalid ZIP stream: EOCD not found.');
  if KeptCount + Integer(TotalEntries) > Length(KeptEntries) then
  SetLength(KeptEntries, KeptCount + Integer(TotalEntries));
  Src.Position := CentralDirOffset;
  ii := 0;
  while ii < TotalEntries do
    begin
      Entry.FileName := '';
      Entry.ExtraField := nil;
      Entry.FileComment := '';
      Src.ReadBuffer(Entry.CDHeader, SizeOf(TCentralDirHeader));
      if Entry.CDHeader.Signature <> SIG_CENTRAL_DIR then
      raise Exception.Create('Corrupt Central Directory header.');
      SetLength(Entry.FileName, Entry.CDHeader.FileNameLength);
      if Entry.CDHeader.FileNameLength > 0 then
      Src.ReadBuffer(Entry.FileName[1], Entry.CDHeader.FileNameLength);
      SetLength(Entry.ExtraField, Entry.CDHeader.ExtraFieldLength);
      if Entry.CDHeader.ExtraFieldLength > 0 then
      Src.ReadBuffer(Entry.ExtraField[0], Entry.CDHeader.ExtraFieldLength);
      SetLength(Entry.FileComment, Entry.CDHeader.FileCommentLength);
      if Entry.CDHeader.FileCommentLength > 0 then
      Src.ReadBuffer(Entry.FileComment[1], Entry.CDHeader.FileCommentLength);
      NextCDPos := Src.Position;
      if KeepFile(string(Entry.FileName),  newItem.FileName, rmvlist) then
        begin
          ParseZip64CentralExtra(Entry);
          Src.Position := Entry.TrueLocalOffset;
          Src.ReadBuffer(LFH, SizeOf(LFH));
          if LFH.Signature <> SIG_LOCAL_FILE_HEADER then
            raise Exception.CreateFmt('Invalid Local File Header for %s', [Entry.FileName]);
          LocalIsZip64 := Entry.IsZip64Entry or (LFH.VersionNeeded >= 45);
          if (not LocalIsZip64) and (LFH.ExtraFieldLength > 0) then
            begin
              Src.Position := Entry.TrueLocalOffset + SizeOf(TLocalFileHeader) + LFH.FileNameLength;
              LocalIsZip64 := HasZip64LocalExtra(Src, LFH.ExtraFieldLength);
            end;
          RawBlockSize := SizeOf(TLocalFileHeader) +
          LFH.FileNameLength +
          LFH.ExtraFieldLength +
          Int64(Entry.TrueCompressedSize);
          // Handle Data Descriptor (Bit 3): 20/24 bytes for ZIP64, 12/16 bytes for ZIP32
          if (LFH.Flags and $0008) <> 0 then
            begin
              Src.Position := Int64(Entry.TrueLocalOffset) + RawBlockSize;
              Src.ReadBuffer(DataDescSig, SizeOf(DataDescSig));
              if LocalIsZip64 then
                begin
                  if DataDescSig = SIG_DATA_DESCRIPTOR then
                    Inc(RawBlockSize, 24)
                  else
                    Inc(RawBlockSize, 20);
                end
              else
                begin
                  if DataDescSig = SIG_DATA_DESCRIPTOR then
                    Inc(RawBlockSize, 16)
                  else
                    Inc(RawBlockSize, 12);
                end;
            end;
          NewLocalOffset := Dst.Position;
          Src.Position := Entry.TrueLocalOffset;
          Dst.CopyFrom(Src, RawBlockSize);
          Entry.TrueLocalOffset := UInt64(NewLocalOffset);
          RebuildCentralExtraForOutput(Entry);
          KeptEntries[KeptCount] := Entry;
          Inc(KeptCount);
        end;
      Src.Position := NextCDPos;
      Inc(ii);
    end;
end;

procedure UpdateZip(const SrcZipFile : string;
                    const rmvlist: array of string;
                    const newItem: TZipMemoryEntry;
                    pw: longint= $ABCD);
//                                  const newItem: array of TZipMemoryEntry);
var Src, Dst: TFileStream;
    TempZipper: TZipper;
    TempZipStream: TMemoryStream;
    KeptEntries: TCopiedEntryArray;
    KeptCount, ii: Integer;
    CDStartOffset, CDEndOffset, CDSize, Z64EOCDOffset: UInt64;
    DstEOCD: TEndOfCentralDir;
    Z64EOCD: TZip64EOCD;
    Z64Locator: TZip64EOCDLocator;
    IsSameFile, NeedZip64Archive: Boolean;
    dstFile, CleanName, bak: string;
begin
  dstFile := ChangeFileExt(srcZipFile, '.!!!');
  IsSameFile := SameFileName(ExpandFileName(SrcZipFile), ExpandFileName(dstFile));

  if IsSameFile then
    dstFile := ChangeFileExt(dstFile, '.@@@');

  TempZipStream := nil;
  KeptEntries := nil;
  KeptCount := 0;
// Compress newItem.stream into a in-memory ZIP stream
  if Assigned(newItem.Stream) then
    begin
      if Pos('_.', ExtractFileName(SrcZipFile)) > 0 then
        TempZipStream := newItem.Stream   //newItem is xored zipstream
      else // new item is a plain memory stream
        begin
          TempZipStream := TMemoryStream.Create;
          TempZipper := TZipper.Create;
          try
            //for ii := Low(newItem) to High(newItem) do
              //begin
            if Assigned(newItem.Stream) then
              begin
                newItem.Stream.Position := 0;
                CleanName := NormalizePath(newItem.FileName);
                if pw <>0 then XorStream(newitem.Stream, pw);
                TempZipper.Entries.AddFileEntry(newItem.Stream, CleanName);
              end;
    //            end;
            TempZipper.SaveToStream(TempZipStream);
          finally
            TempZipper.Free;
          end;
        end;
    end;
  Src := TFileStream.Create(SrcZipFile, fmOpenRead or fmShareDenyWrite);
  try
    Dst := TFileStream.Create(dstFile, fmCreate);
    try
      //  copy all entries from SrcZipFile except those listed in rmvlist
      AppendRawEntriesFromStream(Src, Dst, KeptEntries, KeptCount,
                                 rmvlist, newItem);
      // copy newly compressed entries from TempZipStream
      if Assigned(TempZipStream) and (TempZipStream.Size > 0) then
        begin
          TempZipStream.Position := 0;
          AppendRawEntriesFromStream(TempZipStream, Dst, KeptEntries, KeptCount,
                                      [], default(TZipMemoryEntry));
        end;
      // Write/combine Central Directory
      CDStartOffset := UInt64(Dst.Position);
      for ii := 0 to KeptCount - 1 do
        begin
          Dst.WriteBuffer(KeptEntries[ii].CDHeader, SizeOf(TCentralDirHeader));
          if Length(KeptEntries[ii].FileName) > 0 then
            Dst.WriteBuffer(KeptEntries[ii].FileName[1], Length(KeptEntries[ii].FileName));
          if Length(KeptEntries[ii].ExtraField) > 0 then
            Dst.WriteBuffer(KeptEntries[ii].ExtraField[0], Length(KeptEntries[ii].ExtraField));
          if Length(KeptEntries[ii].FileComment) > 0 then
            Dst.WriteBuffer(KeptEntries[ii].FileComment[1], Length(KeptEntries[ii].FileComment));
        end;
      CDEndOffset := UInt64(Dst.Position);
      CDSize := CDEndOffset - CDStartOffset;
      // check if the final archive requires ZIP64 EOCD records
      NeedZip64Archive := (KeptCount >= $FFFF) or
                          (CDSize >= $FFFFFFFF) or
                          (CDStartOffset >= $FFFFFFFF);
      if NeedZip64Archive then
        begin
          Z64EOCDOffset := UInt64(Dst.Position);
          FillChar(Z64EOCD, SizeOf(Z64EOCD), 0);
          Z64EOCD.Signature := SIG_ZIP64_EOCD;
          Z64EOCD.RecordSize := SizeOf(TZip64EOCD) - 12; // 44 bytes
          Z64EOCD.VersionMadeBy := 45;
          Z64EOCD.VersionNeeded := 45;
          Z64EOCD.EntriesOnDisk := UInt64(KeptCount);
          Z64EOCD.TotalEntries := UInt64(KeptCount);
          Z64EOCD.CentralDirSize := CDSize;
          Z64EOCD.CentralDirOffset := CDStartOffset;
          Dst.WriteBuffer(Z64EOCD, SizeOf(Z64EOCD));
          FillChar(Z64Locator, SizeOf(Z64Locator), 0);
          Z64Locator.Signature := SIG_ZIP64_EOCD_LOCATOR;
          Z64Locator.Zip64EOCDOffset := Z64EOCDOffset;
          Z64Locator.TotalDisks := 1;
          Dst.WriteBuffer(Z64Locator, SizeOf(Z64Locator));
        end;
      // Write standard 32-bit EOCD (with $FF... sentinels if promoted to ZIP64)
      FillChar(DstEOCD, SizeOf(DstEOCD), 0);
      DstEOCD.Signature := SIG_END_OF_CENTRAL;
      if KeptCount >= $FFFF then
        begin
          DstEOCD.EntriesOnDisk := $FFFF;
          DstEOCD.TotalEntries := $FFFF;
        end
      else
        begin
          DstEOCD.EntriesOnDisk := UInt16(KeptCount);
          DstEOCD.TotalEntries := UInt16(KeptCount);
        end;
      if CDSize >= $FFFFFFFF then
        DstEOCD.CentralDirSize := $FFFFFFFF
      else
        DstEOCD.CentralDirSize := UInt32(CDSize);
      if CDStartOffset >= $FFFFFFFF then
        DstEOCD.CentralDirOffset := $FFFFFFFF
      else
        DstEOCD.CentralDirOffset := UInt32(CDStartOffset);
      Dst.WriteBuffer(DstEOCD, SizeOf(DstEOCD));
    finally
      Dst.Free;
    end;
  finally
    Src.Free;
    tempZipStream := nil
   // TempZipStream.Free;
  end;
  bak := ChangeFileExt(srcZipFile, '.~');  // FormatDateTime('hhmmnn', now);
  DeleteFile(bak);
  if not RenameFile(SrcZipFile, bak) then
    raise Exception.Create(bak + ' is locked');
  if not RenameFile(dstFile, SrcZipFile) then
      raise Exception.CreateFmt('Could not rename temp file %s' +
               #13' to %s ', [dstFile, SrcZipFile]);
end;


procedure UpdateZip(const SrcZipFile: string; const rmvlist: array of string); overload;
begin
  UpdateZip(SrcZipFile, rmvlist, Default(TZipMemoryEntry))
end;


function ZipItemNames(Stream: TStream): string;
var TotalEntries, CentralDirOffset, ii: UInt64;
    CDH: TCentralDirHeader;
    FileNameBuf: TBytes;
    EntryName: string;
begin
  result := '';
  if (Stream = nil)then
    Exit;
  if not FindCentralDirectory(Stream, TotalEntries, CentralDirOffset) then
    Exit;
  Stream.Position := CentralDirOffset;
  for ii := 1 to TotalEntries do    //totalEntries is non neg
    begin
      Stream.ReadBuffer(CDH, SizeOf(CDH));
      if CDH.Signature <> $02014B50 then
        raise Exception.Create('Invalid Central Directory signature');

      if CDH.FileNameLength > 0 then
        begin
          SetLength(FileNameBuf, CDH.FileNameLength);
          Stream.ReadBuffer(FileNameBuf[0], CDH.FileNameLength);
          SetString(EntryName, PAnsiChar(@FileNameBuf[0]), CDH.FileNameLength);
          result += '"' +EntryName +'",';
        end
      else
        result += ',';
      if (CDH.ExtraFieldLength > 0) or (CDH.FileCommentLength > 0) then
        Stream.Seek(Int64(CDH.ExtraFieldLength)
        + Int64(CDH.FileCommentLength), soCurrent);
    end;
  result := copy( result, 1, Length(result)-1);
end;

function ZipItemNames(ZipNam: TFilename): string;
var fs: TFileStream;
begin
  result := ',';
  if not FileExists(ZipNam) then
    Exit;
  fs:= TFileStream.Create(ZipNam, fmOpenRead or fmShareDenyWrite);
  try
    result := ZipItemNames(fs);
  finally
    fs.Free;
  end;
end;

procedure XorStream(AStream: TMemoryStream; key: longint = $ABCD);
var P: PByte; ii, KeyLen: SizeInt; kk: longint; Akey: TBytes;
begin
  if  (AStream.Size = 0) then Exit;
  keyLen := sizeof(longint);
  kk := AStream.Size *1000 +key;  // preset key,
  SetLength(Akey, keyLen);
  Move(kk, Akey[0], keyLen);
  AStream.position := 0;
  P := AStream.Memory;
  for ii := 0 to AStream.Size - 1 do
    begin
      P^ := P^ xor Byte(AKey[(ii mod KeyLen) + 1]);
      Inc(P);
    end;
end;

end.


