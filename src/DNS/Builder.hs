-- | Pure construction of NXDOMAIN responses.
module DNS.Builder
  ( buildNXDomain
  )
where

import DNS.Parser (ParsedQuery (..))
import Data.Bits ((.|.))
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Builder (Builder, byteString, toLazyByteString, word16BE, word8)
import Data.ByteString.Lazy qualified as BL
import Data.Word (Word8)


{- | Build a well-formed NXDOMAIN response to a parsed query, echoing
its question section verbatim (master reference §4.4, steps 1-8;
step 9, the OPT record, is out of scope for this milestone, so
ARCOUNT is always @0x0000@).
-}
buildNXDomain :: ParsedQuery -> ByteString
buildNXDomain pq =
  BL.toStrict . toLazyByteString $
    word16BE (pqId pq) -- step 1: ID, copied from query
      <> word8 (0x80 .|. recursionDesiredBit) -- step 2: QR=1, OPCODE=0, AA=0, TC=0, RD copied
      <> word8 0x03 -- step 3: RA=0, Z=0, RCODE=3 (NXDOMAIN)
      <> word16BE 0x0001 -- step 4: QDCOUNT
      <> word16BE 0x0000 -- step 5: ANCOUNT
      <> word16BE 0x0000 -- step 6: NSCOUNT
      <> word16BE 0x0000 -- step 7: ARCOUNT
      <> questionEcho -- step 8: verbatim question echo
 where
  recursionDesiredBit :: Word8
  recursionDesiredBit = if pqRecursionDesired pq then 0x01 else 0x00

  questionEcho :: Builder
  questionEcho =
    byteString $
      BS.take (pqQuestionEnd pq - 12) (BS.drop 12 (pqRawMessage pq))
