{- | Pure construction of self-generated DNS responses: NXDOMAIN,
NOTIMP, FORMERR, and BADVERS, each optionally carrying an echoed
EDNS(0) OPT record (master reference §4.4, §5.4, §5.5).
-}
module DNS.Builder
  ( buildNXDomain
  , buildNOTIMP
  , buildFORMERR
  , buildBADVERS
  , buildServFail
  )
where

import DNS.Parser (OptInfo, ParsedQuery (..))
import Data.Bits (shiftL, (.|.))
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Builder (Builder, byteString, toLazyByteString, word16BE, word8)
import Data.ByteString.Lazy qualified as BL
import Data.Word (Word16, Word8)


{- | The UDP payload size this proxy advertises in self-generated OPT
records (master reference §5.4 note: 1232 is the post-2020
operational consensus).
-}
proxyPayloadSize :: Word16
proxyPayloadSize = 1232


{- | Build the 11-byte EDNS(0) OPT pseudo-record echoed in a
self-generated response when the query carried one (master
reference §5.4). @extRcode@ is 0x00 for every response except
BADVERS, which uses 0x01 (the upper 8 bits of extended RCODE 16).

The DO bit and RDATA options are not echoed: the proxy's own
answers carry no DNSSEC data and no RDATA options in this
milestone.
-}
buildOPT :: Word8 -> Builder
buildOPT extRcode =
  word8 0x00 -- NAME: root
    <> word16BE 41 -- TYPE: OPT
    <> word16BE proxyPayloadSize -- CLASS: advertised payload size
    <> word8 extRcode -- TTL byte 1: EXTENDED-RCODE
    <> word8 0x00 -- TTL byte 2: VERSION (this proxy implements version 0)
    <> word16BE 0x0000 -- TTL bytes 3-4: DO=0, Z=0
    <> word16BE 0x0000 -- RDLENGTH: no options


{- | Append the OPT echo (and bump ARCOUNT to 1) when the query
carried one.
-}
optTail :: Word8 -> Maybe OptInfo -> (Word16, Builder)
optTail _ Nothing = (0x0000, mempty)
optTail extRcode (Just _) = (0x0001, buildOPT extRcode)


questionEcho :: ParsedQuery -> Builder
questionEcho pq =
  byteString $
    BS.take (pqQuestionEnd pq - 12) (BS.drop 12 (pqRawMessage pq))


{- | Build a well-formed NXDOMAIN response to a parsed query, echoing
its question section verbatim and, if @optInfo@ is 'Just', echoing
an EDNS(0) OPT record (master reference §4.4 steps 1-9, §5.4).
-}
buildNXDomain :: ParsedQuery -> Maybe OptInfo -> ByteString
buildNXDomain pq optInfo =
  toBytes $
    word16BE (pqId pq) -- step 1: ID, copied from query
      <> word8 (0x80 .|. recursionDesiredBit pq) -- step 2: QR=1, OPCODE=0, AA=0, TC=0, RD copied
      <> word8 0x03 -- step 3: RA=0, Z=0, RCODE=3 (NXDOMAIN)
      <> word16BE 0x0001 -- step 4: QDCOUNT
      <> word16BE 0x0000 -- step 5: ANCOUNT
      <> word16BE 0x0000 -- step 6: NSCOUNT
      <> word16BE arcount -- step 7: ARCOUNT
      <> questionEcho pq -- step 8: verbatim question echo
      <> optBuilder -- step 9: OPT echo, if present
 where
  (arcount, optBuilder) = optTail 0x00 optInfo


{- | Build a NOTIMP response (master reference §3.1, §4.4): the
query's OPCODE bits are copied (not zeroed) into the response
flags, and the question is echoed since it parsed successfully.
-}
buildNOTIMP :: ParsedQuery -> Maybe OptInfo -> ByteString
buildNOTIMP pq optInfo =
  toBytes $
    word16BE (pqId pq)
      <> word8 (0x80 .|. opcodeBits .|. recursionDesiredBit pq)
      <> word8 0x04 -- RA=0, Z=0, RCODE=4 (NOTIMP)
      <> word16BE 0x0001
      <> word16BE 0x0000
      <> word16BE 0x0000
      <> word16BE arcount
      <> questionEcho pq
      <> optBuilder
 where
  opcodeBits = pqOpcode pq `shiftL` 3 -- bits 1-4 of byte 2
  (arcount, optBuilder) = optTail 0x00 optInfo


{- | Build a FORMERR response (master reference §3.2, §11 #10): no
question is echoed (the query was malformed, or had more than one
candidate question to choose from), so QDCOUNT is always 0.
@queryId@/@recursionDesired@ are read directly from the raw query
bytes via 'DNS.Parser.readIdAndRd' by the caller when no
'ParsedQuery' is available (e.g. a question that failed to parse at
all); when the question /did/ parse (e.g. QDCOUNT > 1), the caller
passes its 'pqId'/'pqRecursionDesired' instead. Either way this
function only needs the two raw values, not a full 'ParsedQuery'.
-}
buildFORMERR :: Word16 -> Bool -> Maybe OptInfo -> ByteString
buildFORMERR queryId recursionDesired optInfo =
  toBytes $
    word16BE queryId
      <> word8 (0x80 .|. rdBit)
      <> word8 0x01 -- RA=0, Z=0, RCODE=1 (FORMERR)
      <> word16BE 0x0000 -- QDCOUNT: no question echoed
      <> word16BE 0x0000
      <> word16BE 0x0000
      <> word16BE arcount
      <> optBuilder
 where
  rdBit = if recursionDesired then 0x01 else 0x00
  (arcount, optBuilder) = optTail 0x00 optInfo


{- | Build a BADVERS response (master reference §5.5; RFC 6891
§6.1.3): the header's 4-bit RCODE is 0 (the low nibble of extended
RCODE 16); the upper 8 bits (0x01) live in the echoed OPT's
EXTENDED-RCODE byte. The question is echoed since it parsed fine —
only the EDNS version was unsupported. The OPT is always present
(that's why this builder is being called), so there is no
@Maybe OptInfo@ parameter here.
-}
buildBADVERS :: ParsedQuery -> ByteString
buildBADVERS pq =
  toBytes $
    word16BE (pqId pq)
      <> word8 (0x80 .|. recursionDesiredBit pq)
      <> word8 0x00 -- RA=0, Z=0, RCODE nibble=0 (extended RCODE 16's low bits)
      <> word16BE 0x0001 -- QDCOUNT: question echoed
      <> word16BE 0x0000
      <> word16BE 0x0000
      <> word16BE 0x0001 -- ARCOUNT: OPT always present here
      <> questionEcho pq
      <> buildOPT 0x01 -- EXTENDED-RCODE upper 8 bits = 0x01


{- | Build a SERVFAIL response: the placeholder for a whitelisted
name until Milestone 4 adds upstream forwarding (master reference
§9.1 step 6 — SERVFAIL is the proxy's own "should forward but
can't" signal). Question is echoed since it parsed fine; OPT is
echoed under the same rule as the other self-generated responses.
-}
buildServFail :: ParsedQuery -> Maybe OptInfo -> ByteString
buildServFail pq optInfo =
  toBytes $
    word16BE (pqId pq)
      <> word8 (0x80 .|. recursionDesiredBit pq)
      <> word8 0x02 -- RA=0, Z=0, RCODE=2 (SERVFAIL)
      <> word16BE 0x0001
      <> word16BE 0x0000
      <> word16BE 0x0000
      <> word16BE arcount
      <> questionEcho pq
      <> optBuilder
 where
  (arcount, optBuilder) = optTail 0x00 optInfo


recursionDesiredBit :: ParsedQuery -> Word8
recursionDesiredBit pq = if pqRecursionDesired pq then 0x01 else 0x00


toBytes :: Builder -> ByteString
toBytes = BL.toStrict . toLazyByteString
