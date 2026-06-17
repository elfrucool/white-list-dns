{- | Pure decoding of DNS query messages.

This module decodes the wire-format 12-byte header and the first
question section of a DNS message. It implements only the
non-pointer path of RFC 1035 §3.1's name-decoding algorithm
(master reference §2.3) for the QNAME itself: a compression pointer
(label-length octet with top bits @11@) in the question is reported
as 'UnsupportedCompressionPointer' rather than followed. Compression
pointers in resource-record owner names (additional section) ARE
followed, but only to advance past them ('skipName'); their target
labels are never decoded.
-}
module DNS.Parser
  ( ParsedQuery (..)
  , ParseError (..)
  , OptInfo (..)
  , parseQuery
  , scanAdditional
  , readIdAndRd
  )
where

import Data.Bits (shiftL, shiftR, (.&.), (.|.))
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.Word (Word16, Word8)


-- | Errors that can occur while decoding a query message.
data ParseError
  = {- | The message is shorter than the 12-byte header; there is no
    ID to copy into a response, so the message must be dropped.
    -}
    HeaderTruncated
  | {- | The header parsed, but the question section ran past the
    end of the message or a label was cut off. Unlike
    'HeaderTruncated', the message has an ID and (master reference
    §12 Phase 3) should get a parseable FORMERR rather than being
    dropped.
    -}
    QuestionTruncated
  | -- | A label-length octet has reserved top bits (@01@ or @10@).
    ReservedLabelType
  | {- | A label-length octet in the QNAME is a compression pointer
    (top bits @11@), which this decoder does not follow (compression
    is not legal in the question section, RFC 1035 §3.4).
    -}
    UnsupportedCompressionPointer
  | {- | More than one OPT (TYPE 41) record was found in the
    additional section (RFC 6891 §6.1.1).
    -}
    MultipleOPT
  | {- | A query (OPCODE=0) carried a non-empty answer or authority
    section, which is abnormal for a question (master reference
    §3.4).
    -}
    NonEmptyAnswerSection
  deriving (Eq, Show)


{- | The decoded header fields and question section needed to build a
response for this milestone.
-}
data ParsedQuery = ParsedQuery
  { pqId :: Word16
  -- ^ Message ID (header bytes 0-1), copied verbatim into responses.
  , pqRecursionDesired :: Bool
  -- ^ The RD bit (header byte 2, bit 0x01).
  , pqOpcode :: Word8
  -- ^ The OPCODE field (header byte 2, bits 1-4, mask 0x78 >> 3).
  , pqQdcount :: Word16
  -- ^ QDCOUNT as parsed from the header (bytes 4-5).
  , pqAncount :: Word16
  -- ^ ANCOUNT (bytes 6-7); expected 0 in a well-formed query.
  , pqNscount :: Word16
  -- ^ NSCOUNT (bytes 8-9); expected 0 in a well-formed query.
  , pqArcount :: Word16
  {- ^ ARCOUNT (bytes 10-11); the additional-section record count
  'scanAdditional' walks.
  -}
  , pqQName :: [ByteString]
  {- ^ Decoded QNAME labels, e.g. @["example", "com"]@. The root
  name is the empty list.
  -}
  , pqQType :: Word16
  , pqQClass :: Word16
  , pqRawMessage :: ByteString
  {- ^ The full original message, so the question section can be
  echoed verbatim (master reference §4.2).
  -}
  , pqQuestionEnd :: Int
  -- ^ Offset of the first byte after QCLASS.
  }
  deriving (Eq, Show)


{- | EDNS(0) OPT pseudo-record fields relevant to this proxy (RFC 6891
§6.1.2-§6.1.4).
-}
data OptInfo = OptInfo
  { optPayloadSize :: Word16
  -- ^ OPT CLASS field: requestor's advertised UDP payload size.
  , optVersion :: Word8
  -- ^ OPT TTL byte 2: EDNS version.
  , optExtRcode :: Word8
  -- ^ OPT TTL byte 1: extended RCODE, upper 8 bits.
  , optDoBit :: Bool
  -- ^ OPT TTL byte 3, bit 0x80: DNSSEC OK.
  }
  deriving (Eq, Show)


-- | Decode a DNS query message's header and first question section.
parseQuery :: ByteString -> Either ParseError ParsedQuery
parseQuery bs
  | BS.length bs < 12 = Left HeaderTruncated
  | otherwise = do
      (labels, next) <- parseLabels bs 12
      let questionEnd = next + 4
      if questionEnd > BS.length bs
        then Left QuestionTruncated
        else
          Right
            ParsedQuery
              { pqId = readWord16BE bs 0
              , pqRecursionDesired = (BS.index bs 2 .&. 0x01) /= 0
              , pqOpcode = (BS.index bs 2 .&. 0x78) `shiftR` 3
              , pqQdcount = readWord16BE bs 4
              , pqAncount = readWord16BE bs 6
              , pqNscount = readWord16BE bs 8
              , pqArcount = readWord16BE bs 10
              , pqQName = labels
              , pqQType = readWord16BE bs next
              , pqQClass = readWord16BE bs (next + 2)
              , pqRawMessage = bs
              , pqQuestionEnd = questionEnd
              }


{- | Read the message ID and RD bit straight from the 12-byte header,
without requiring the question section to parse. The caller is
responsible for ensuring @bs@ is at least 12 bytes long (every
'ParseError' other than 'HeaderTruncated' guarantees this).

Used by 'DNS.Pipeline' to build a FORMERR response when the
question itself failed to parse: the response still needs to copy
the query's ID and RD bit, but there is no 'ParsedQuery' to read
them from.
-}
readIdAndRd :: ByteString -> (Word16, Bool)
readIdAndRd bs = (readWord16BE bs 0, (BS.index bs 2 .&. 0x01) /= 0)


{- | Decode the length-prefixed labels of a QNAME starting at the
given offset, returning the labels (in order) and the offset of
the first byte after the terminating root label.
-}
parseLabels :: ByteString -> Int -> Either ParseError ([ByteString], Int)
parseLabels bs = go []
 where
  go acc pos
    | pos >= BS.length bs = Left QuestionTruncated
    | otherwise =
        let len = BS.index bs pos
         in if len .&. 0xC0 == 0xC0
              then Left UnsupportedCompressionPointer
              else
                if len .&. 0xC0 /= 0x00
                  then Left ReservedLabelType
                  else
                    if len == 0
                      then Right (reverse acc, pos + 1)
                      else
                        let labelStart = pos + 1
                            labelEnd = labelStart + fromIntegral len
                         in if labelEnd > BS.length bs
                              then Left QuestionTruncated
                              else
                                go
                                  (BS.take (fromIntegral len) (BS.drop labelStart bs) : acc)
                                  labelEnd


{- | Read a big-endian 'Word16' starting at the given byte offset.
The caller is responsible for ensuring @bs@ has at least
@offset + 2@ bytes.
-}
readWord16BE :: ByteString -> Int -> Word16
readWord16BE bs offset =
  (fromIntegral (BS.index bs offset) `shiftL` 8)
    .|. fromIntegral (byteAt (offset + 1))
 where
  byteAt :: Int -> Word8
  byteAt = BS.index bs


{- | Read a big-endian 32-bit value starting at the given byte offset,
returned as four separate bytes (caller picks apart whichever it
needs; used here only for the OPT pseudo-RR's TTL field, which is
not a single semantic integer).
-}
readBytes4 :: ByteString -> Int -> (Word8, Word8, Word8, Word8)
readBytes4 bs offset =
  (BS.index bs offset, BS.index bs (offset + 1), BS.index bs (offset + 2), BS.index bs (offset + 3))


{- | Advance a cursor past an RR owner NAME without decoding its
labels (RFC 1035 §4.1.4). Returns the offset of the first byte
after the name in its original wire location.

This is the "skip" counterpart to 'parseLabels': it is used only
for RR-frame scanning in the additional section (master reference
§5.1), where owner names may be compressed and we only need to
advance past them, not collect their content. Per the §2.3
algorithm, the returned offset is fixed at the first label-length
octet encountered that is either the root label or a compression
pointer — whichever comes first. Since we never need the pointer's
*target* (we don't decode the name), we don't follow it: the offset
right after the pointer's two bytes is already the answer, so no
loop guard is needed here (unlike full name decoding, this
function never revisits an offset).
-}
skipName :: ByteString -> Int -> Either ParseError Int
skipName bs = go
 where
  len :: Int
  len = BS.length bs

  go :: Int -> Either ParseError Int
  go pos
    | pos >= len = Left QuestionTruncated
    | otherwise =
        let l = BS.index bs pos
         in if l .&. 0xC0 == 0xC0
              then
                if pos + 1 >= len
                  then Left QuestionTruncated
                  else Right (pos + 2)
              else
                if l .&. 0xC0 /= 0x00
                  then Left ReservedLabelType
                  else
                    if l == 0
                      then Right (pos + 1)
                      else
                        let labelStart = pos + 1
                            labelEnd = labelStart + fromIntegral l
                         in if labelEnd > len
                              then Left QuestionTruncated
                              else go labelEnd


optType :: Word16
optType = 41


{- | Scan the ANCOUNT + NSCOUNT + ARCOUNT sections following the
question for an EDNS(0) OPT record (master reference §5.1). The
caller passes the full message and the offset of the first byte
after the question (i.e. 'pqQuestionEnd').

This is a separate pure function from 'parseQuery' rather than a
field populated within it: by the time this scan can fail
('MultipleOPT', 'NonEmptyAnswerSection'), the question has already
parsed successfully, so the caller ('DNS.Pipeline') still has a
usable 'ParsedQuery' to build a FORMERR with.
-}
scanAdditional :: ByteString -> Int -> Word16 -> Word16 -> Word16 -> Either ParseError (Maybe OptInfo)
scanAdditional bs questionEnd ancount nscount arcount
  | ancount /= 0 || nscount /= 0 = Left NonEmptyAnswerSection
  | otherwise = go questionEnd (fromIntegral arcount) Nothing
 where
  msgLen = BS.length bs

  go :: Int -> Int -> Maybe OptInfo -> Either ParseError (Maybe OptInfo)
  go _ 0 acc = Right acc
  go pos remaining acc = do
    afterName <- skipName bs pos
    if afterName + 10 > msgLen
      then Left QuestionTruncated
      else do
        let rrType = readWord16BE bs afterName
            rrClass = readWord16BE bs (afterName + 2)
            (ttl1, ttl2, ttl3, _ttl4) = readBytes4 bs (afterName + 4)
            rdlength = fromIntegral (readWord16BE bs (afterName + 8)) :: Int
            rdataStart = afterName + 10
            nextPos = rdataStart + rdlength
        if nextPos > msgLen
          then Left QuestionTruncated
          else
            if rrType == optType
              then case acc of
                Just _ -> Left MultipleOPT
                Nothing ->
                  let info =
                        OptInfo
                          { optPayloadSize = rrClass
                          , optExtRcode = ttl1
                          , optVersion = ttl2
                          , optDoBit = (ttl3 .&. 0x80) /= 0
                          }
                   in go nextPos (remaining - 1) (Just info)
              else go nextPos (remaining - 1) acc
