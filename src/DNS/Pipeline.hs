{- | Combines parsing and response building into the single black-box
contract used by the listener modules.
-}
module DNS.Pipeline
  ( IsAllowed
  , handleMessage
  )
where

import DNS.Builder (buildBADVERS, buildFORMERR, buildNOTIMP, buildNXDomain)
import DNS.Parser
  ( OptInfo (optVersion)
  , ParseError (HeaderTruncated)
  , ParsedQuery (..)
  , parseQuery
  , readIdAndRd
  , scanAdditional
  )
import Data.ByteString (ByteString)
import Data.Word (Word16)


{- | Whether a query's QNAME is whitelisted, supplied by the caller (in
production, a partial application of 'DNS.Whitelist.isAllowed' to the
'DNS.Whitelist.Matcher' loaded once at startup). Kept abstract here so
'DNS.Pipeline' depends only on this shape, not on 'DNS.Whitelist's
'DNS.Whitelist.Matcher' type.
-}
type IsAllowed = [ByteString] -> Bool


{- | The proxy's response choice for a single query, decided by
'decide' and turned into bytes by 'buildResponse'. Splitting these
apart keeps the routing logic (which builder applies) separate
from byte construction (how each builder lays out its bytes).
-}
data QueryDecision
  = SendNXDomain ParsedQuery (Maybe OptInfo)
  | SendNOTIMP ParsedQuery (Maybe OptInfo)
  | {- | No question is ever echoed in a FORMERR (master reference
    §11 #10), so this carries only the query's ID, RD bit, and
    whatever OPT could be identified — never a full 'ParsedQuery'.
    -}
    SendFORMERR Word16 Bool (Maybe OptInfo)
  | SendBADVERS ParsedQuery
  | -- | A whitelisted name: forwarded to an upstream resolver (see 'Forward').
    SendAllowed ParsedQuery (Maybe OptInfo)


{- | The ability to resolve a whitelisted query against an upstream
resolver, supplied by the caller (in production, a partial
application of 'DNS.Forwarder.forward'). Kept abstract here so
'DNS.Pipeline' depends only on this shape, not on 'DNS.Forwarder's
'DNS.Forwarder.Transport'/ID-counter plumbing.
-}
type Forward = ParsedQuery -> Maybe OptInfo -> ByteString -> IO ByteString


{- | Decode a raw query message and build its response.

'Nothing' means the message could not even be assigned an ID
(shorter than the 12-byte header) and must be dropped silently;
every other malformed or unsupported message now gets a parseable
response (NOTIMP, FORMERR, or BADVERS) rather than being dropped.
-}
handleMessage :: IsAllowed -> Forward -> ByteString -> IO (Maybe ByteString)
handleMessage isAllowed fwd bs = traverse (buildResponse fwd) (decide isAllowed bs)


decide :: IsAllowed -> ByteString -> Maybe QueryDecision
decide isAllowed bs = case parseQuery bs of
  Left HeaderTruncated -> Nothing
  Left _ ->
    let (queryId, rd) = readIdAndRd bs
     in Just (SendFORMERR queryId rd Nothing)
  Right pq -> Just (decideFromQuery isAllowed pq)


{- | Route a successfully-parsed question to the right response,
per master reference §3.1 (OPCODE), §3.2/§11 #10 (QDCOUNT), §3.4
(ANCOUNT/NSCOUNT), and §5.1/§5.5 (OPT/BADVERS).
-}
decideFromQuery :: IsAllowed -> ParsedQuery -> QueryDecision
decideFromQuery isAllowed pq
  | pqOpcode pq /= 0 = case optScan of
      Left _ -> formerr Nothing
      Right optInfo -> SendNOTIMP pq optInfo
  | pqQdcount pq > 1 = case optScan of
      Left _ -> formerr Nothing
      Right optInfo -> formerr optInfo
  | otherwise = case optScan of
      Left _ -> formerr Nothing
      Right (Just oi)
        | optVersion oi /= 0 -> SendBADVERS pq
      Right optInfo
        | isAllowed (pqQName pq) -> SendAllowed pq optInfo
        | otherwise -> SendNXDomain pq optInfo
 where
  optScan =
    scanAdditional
      (pqRawMessage pq)
      (pqQuestionEnd pq)
      (pqAncount pq)
      (pqNscount pq)
      (pqArcount pq)
  formerr = SendFORMERR (pqId pq) (pqRecursionDesired pq)


buildResponse :: Forward -> QueryDecision -> IO ByteString
buildResponse _ (SendNXDomain pq optInfo) = pure (buildNXDomain pq optInfo)
buildResponse _ (SendNOTIMP pq optInfo) = pure (buildNOTIMP pq optInfo)
buildResponse _ (SendFORMERR queryId rd optInfo) = pure (buildFORMERR queryId rd optInfo)
buildResponse _ (SendBADVERS pq) = pure (buildBADVERS pq)
buildResponse fwd (SendAllowed pq optInfo) = fwd pq optInfo (pqRawMessage pq)
