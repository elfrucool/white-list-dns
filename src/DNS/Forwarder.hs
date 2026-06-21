{- | Upstream resolver communication for whitelisted queries (master
reference §9, §3.6). 'forward' sends a query to a configured list of
upstreams, retries per a configured count, escalates to TCP on a
truncated (TC=1) UDP reply per §9.1 step 5, and synthesizes SERVFAIL
(reusing 'DNS.Builder.buildServFail' unchanged) when every attempt is
exhausted.

The actual socket I/O is hidden behind 'Transport', a
record-of-functions: production code uses 'productionTransport'
(real UDP/TCP sockets), tests inject a fake/scripted 'Transport' to
exercise the retry/fallback/TC sequencing without any network I/O.
-}
module DNS.Forwarder
  ( Transport (..)
  , ForwarderConfig (..)
  , forward
  , newIdCounter
  , productionTransport
  )
where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (race)
import Control.Concurrent.STM
  ( TVar
  , atomically
  , newTVarIO
  , readTVar
  , writeTVar
  )
import Control.Exception (bracket)
import Control.Monad (join)
import DNS.Builder (buildServFail)
import DNS.Framing (recvFramed, sendFramed)
import DNS.Parser (OptInfo, ParsedQuery (..), parseQuery)
import Data.Bits ((.&.))
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Builder (toLazyByteString, word16BE)
import Data.ByteString.Lazy qualified as BL
import Data.Word (Word16)
import Network.Socket
import Network.Socket.ByteString qualified as NSB


{- | The ability to talk to one upstream, abstracted so the
retry/fallback/TC sequencing in 'forward' is testable without real
sockets (per the project's "mock the effect via a record-of-functions
interface" convention).
-}
data Transport = Transport
  { udpAttempt :: HostName -> PortNumber -> ByteString -> (ByteString -> Bool) -> IO (Maybe ByteString)
  {- ^ Send once over a fresh ephemeral UDP socket; read datagrams,
  discarding any that fail the given match predicate, until either a
  match arrives or the per-attempt timeout expires.
  -}
  , tcpAttempt :: HostName -> PortNumber -> ByteString -> IO (Maybe ByteString)
  {- ^ Open a TCP connection, send the (unframed) query with a 2-byte
  length prefix, read one length-prefixed response, close. 'Nothing'
  on connect failure, a connection that closes early, or timeout.
  -}
  }


{- | The resolver tunables an operator configures (master reference §9.3,
§9.4), bundled into one record since they're always supplied together
from @app/Main.hs@'s loaded 'DNS.Config.Config'.
-}
data ForwarderConfig = ForwarderConfig
  { forwarderUpstreams :: [(HostName, PortNumber)]
  -- ^ The configured upstream list, primary first (master reference §9.4).
  , forwarderTimeoutMicros :: Int
  {- ^ Per-attempt timeout in microseconds (master reference §9.3); read by
  @app/Main.hs@ when constructing the 'Transport' passed to 'forward'.
  -}
  , forwarderRetries :: Int
  {- ^ How many additional attempts to make after the first, before giving
  up (master reference §9.3).
  -}
  }


{- | Attempt order per master reference §9.3, generalized for an
arbitrary-length upstream list: cycle through the configured upstreams in
order, repeating from the start, for @retries + 1@ total attempts. For
the historical 2-upstream, 2-retry case this reproduces the original
@[U0, U1, U0]@ sequence. Assumes @upstreams@ is non-empty, which
'DNS.Config' guarantees at load time.
-}
attemptOrder :: [(HostName, PortNumber)] -> Int -> [(HostName, PortNumber)]
attemptOrder upstreams retries = take (retries + 1) (cycle upstreams)


{- | Create the process-wide rewritten-ID counter (master reference §9.2
strategy (b), narrowed per this project's decision: a fresh identifier
distinct from whatever the client sent, not a cryptographically random
one — per-query ephemeral UDP sockets already provide the port-level
anti-spoofing benefit the random-ID recommendation was chiefly aimed
at). Threaded explicitly from @app/Main.hs@ rather than hidden behind a
top-level binding, so the proxy has no implicit global state.
-}
newIdCounter :: IO (TVar Word16)
newIdCounter = newTVarIO 0


-- | Take the next rewritten ID, wrapping from 65535 back to 0.
nextRewriteId :: TVar Word16 -> IO Word16
nextRewriteId counter = atomically $ do
  current <- readTVar counter
  writeTVar counter (current + 1)
  pure current


{- | Send a query to a whitelisted name's upstream, returning the bytes
to relay to the client: either the upstream's (ID-restored) reply, or
a synthesized SERVFAIL if every attempt is exhausted.
-}
forward
  :: TVar Word16
  -> Transport
  -> ForwarderConfig
  -> ParsedQuery
  -> Maybe OptInfo
  -> ByteString
  -> IO ByteString
forward idCounter transport config pq optInfo queryBytes = do
  rewrittenId <- nextRewriteId idCounter
  let rewrittenQuery = writeId rewrittenId queryBytes
      isMatch = responseMatches rewrittenId pq
      order = attemptOrder (forwarderUpstreams config) (forwarderRetries config)
  mReply <- attemptUpstreams transport rewrittenQuery isMatch order
  pure $ case mReply of
    Just reply -> writeId (pqId pq) reply
    Nothing -> buildServFail pq optInfo


{- | Walk the attempt order, returning the first matching UDP reply. A
truncated (TC=1) reply ends the sequence early — RFC 2181 §9 says a
truncated UDP reply must never be relayed, so the only further option
is a TCP retry against that same upstream; whether that TCP retry
succeeds or fails, no further upstream in the list is tried.
-}
attemptUpstreams
  :: Transport -> ByteString -> (ByteString -> Bool) -> [(HostName, PortNumber)] -> IO (Maybe ByteString)
attemptUpstreams _ _ _ [] = pure Nothing
attemptUpstreams transport rewrittenQuery isMatch ((host, port) : rest) = do
  mReply <- udpAttempt transport host port rewrittenQuery isMatch
  case mReply of
    Nothing -> attemptUpstreams transport rewrittenQuery isMatch rest
    Just reply
      | hasTCBitSet reply -> do
          mTcpReply <- tcpAttempt transport host port rewrittenQuery
          pure (mTcpReply >>= \r -> if isMatch r then Just r else Nothing)
      | otherwise -> pure (Just reply)


{- | Does a candidate reply's bytes parse, carry QR=1, and match the
ID/QNAME/QTYPE/QCLASS of the query that was sent (master reference
§9.1 step 2; RFC 1035 §7.3)? A reply that fails any of these is
treated as "this attempt produced nothing usable" rather than relayed.
-}
responseMatches :: Word16 -> ParsedQuery -> ByteString -> Bool
responseMatches expectedId originalQuery replyBytes =
  case parseQuery replyBytes of
    Left _ -> False
    Right replyPq ->
      pqId replyPq == expectedId
        && pqQName replyPq == pqQName originalQuery
        && pqQType replyPq == pqQType originalQuery
        && pqQClass replyPq == pqQClass originalQuery
        && hasQRBitSet replyBytes


hasQRBitSet :: ByteString -> Bool
hasQRBitSet bs = BS.length bs > 2 && (BS.index bs 2 .&. 0x80) /= 0


hasTCBitSet :: ByteString -> Bool
hasTCBitSet bs = BS.length bs > 2 && (BS.index bs 2 .&. 0x02) /= 0


-- | Overwrite the first two bytes (the ID field) of a DNS message.
writeId :: Word16 -> ByteString -> ByteString
writeId newId bs = BL.toStrict (toLazyByteString (word16BE newId)) <> BS.drop 2 bs


{- | The real 'Transport': talks to upstreams over actual UDP/TCP
sockets via "Network.Socket", bounding each attempt by @timeoutMicros@
(master reference §9.3, configurable per 'ForwarderConfig').
-}
productionTransport :: Int -> Transport
productionTransport timeoutMicros =
  Transport
    { udpAttempt = udpAttemptIO timeoutMicros
    , tcpAttempt = tcpAttemptIO timeoutMicros
    }


udpAttemptIO :: Int -> HostName -> PortNumber -> ByteString -> (ByteString -> Bool) -> IO (Maybe ByteString)
udpAttemptIO timeoutMicros host port query isMatch =
  withTimeout timeoutMicros $
    bracket (connectUpstream Datagram host port) close $ \sock -> do
      NSB.sendAll sock query
      recvLoop sock
 where
  recvLoop sock = do
    msg <- NSB.recv sock 65535
    if isMatch msg then pure msg else recvLoop sock


tcpAttemptIO :: Int -> HostName -> PortNumber -> ByteString -> IO (Maybe ByteString)
tcpAttemptIO timeoutMicros host port query = do
  result <-
    withTimeout timeoutMicros $
      bracket (connectUpstream Stream host port) close $ \sock -> do
        sendFramed sock query
        recvFramed sock
  pure (join result)


-- | Race an action against a timeout; 'Nothing' if the timeout wins.
withTimeout :: Int -> IO a -> IO (Maybe a)
withTimeout micros action = do
  outcome <- race (threadDelay micros) action
  pure $ case outcome of
    Left () -> Nothing
    Right a -> Just a


-- | Open a connected socket (UDP or TCP) to an upstream address.
connectUpstream :: SocketType -> HostName -> PortNumber -> IO Socket
connectUpstream sockType host port = do
  addrInfo <- resolveUpstream sockType host port
  sock <- socket (addrFamily addrInfo) (addrSocketType addrInfo) (addrProtocol addrInfo)
  connect sock (addrAddress addrInfo)
  pure sock


resolveUpstream :: SocketType -> HostName -> PortNumber -> IO AddrInfo
resolveUpstream sockType host port = do
  let hints = defaultHints {addrSocketType = sockType}
  addrInfos <- getAddrInfo (Just hints) (Just host) (Just (show port))
  case addrInfos of
    (addrInfo : _) -> pure addrInfo
    [] -> ioError (userError ("DNS.Forwarder: no address found for upstream " <> host))
