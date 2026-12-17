# Freepascal-additional-functions-for-Zip-archive
u_zip32.pas consists the following helper functions and a subclass of TZipper :-
 1.  TUZip32= Class(TUnzipper) // subclass of TUnzipper with Extract2Stream function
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
{ update remove items (specified in rmvlist) from zip archive}

procedure UpdateZip(const SrcZipFile: string;
                                  const rmvlist: array of string;
                                  const newItem: TZipMemoryEntry);  overload;
{ update remove items (specified in rmvlist) from zip archive, and append newItem (from memoryStream) to zip archive}


function ZipItemNames(Stream: TStream): string;  { return archive file ID of a zipsteam as comma separated text}
function ZipItemNames(ZipNam: TFilename): string; {return archive file ID of a zipfile  as comma separated text}

procedure XorStream(AStream: TMemoryStream; key: longint = $ABCD);
{ Simple encryption function for memorystream.  To encrypt: call xorStream before Saving Zipper.SaveToFile. To decrypt: call xorStream after      memorystream.loadfromfile }
                                                                 
