{- | Pure decoding of DNS query messages.

This module decodes the wire-format 12-byte header and the first
question section of a DNS message. It implements only the
non-pointer path of RFC 1035 §3.1's name-decoding algorithm
(master reference §2.3): a compression pointer (label-length octet
with top bits @11@) is reported as 'UnsupportedCompressionPointer'
rather than followed.
-}
module DNS.Parser
  ( ParsedQuery (..)
  , ParseError (..)
  , parseQuery
  )
where

import Data.Bits (shiftL, (.&.), (.|.))
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.Word (Word16, Word8)


-- | Errors that can occur while decoding a query message.
data ParseError
  = {- | The message ends before a required field could be read
    (header shorter than 12 bytes, or the question section runs
    past the end of the message).
    -}
    Truncated
  | -- | A label-length octet has reserved top bits (@01@ or @10@).
    ReservedLabelType
  | {- | A label-length octet is a compression pointer (top bits
    @11@), which this decoder does not follow.
    -}
    UnsupportedCompressionPointer
  deriving (Eq, Show)


{- | The decoded header fields and question section needed to build a
response for this milestone.
-}
data ParsedQuery = ParsedQuery
  { pqId :: Word16
  -- ^ Message ID (header bytes 0-1), copied verbatim into responses.
  , pqRecursionDesired :: Bool
  -- ^ The RD bit (header byte 2, bit 0x01).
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


-- | Decode a DNS query message's header and first question section.
parseQuery :: ByteString -> Either ParseError ParsedQuery
parseQuery bs
  | BS.length bs < 12 = Left Truncated
  | otherwise = do
      (labels, next) <- parseLabels bs 12
      let questionEnd = next + 4
      if questionEnd > BS.length bs
        then Left Truncated
        else
          Right
            ParsedQuery
              { pqId = readWord16BE bs 0
              , pqRecursionDesired = (BS.index bs 2 .&. 0x01) /= 0
              , pqQName = labels
              , pqQType = readWord16BE bs next
              , pqQClass = readWord16BE bs (next + 2)
              , pqRawMessage = bs
              , pqQuestionEnd = questionEnd
              }


{- | Decode the length-prefixed labels of a QNAME starting at the
given offset, returning the labels (in order) and the offset of
the first byte after the terminating root label.
-}
parseLabels :: ByteString -> Int -> Either ParseError ([ByteString], Int)
parseLabels bs = go []
 where
  go acc pos
    | pos >= BS.length bs = Left Truncated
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
                              then Left Truncated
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
