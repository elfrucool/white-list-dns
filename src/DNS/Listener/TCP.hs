{- | TCP transport for the DNS pipeline.

Each message is framed with a 2-byte big-endian length prefix
(RFC 1035 §4.2.2 / master reference §7.1), via 'DNS.Framing'.
-}
module DNS.Listener.TCP
  ( runTCP
  )
where

import Control.Concurrent (forkIO)
import Control.Monad (forever, void)
import DNS.Framing (recvFramed, sendFramed)
import Data.ByteString (ByteString)
import Network.Socket


{- | Bind a TCP socket on @127.0.0.1@ at the given port and answer
each length-framed message using the given handler. If the handler
returns 'Nothing' for a message, no response is written for it but
the connection is kept open for subsequent messages.
-}
runTCP :: PortNumber -> (ByteString -> IO (Maybe ByteString)) -> IO ()
runTCP port handler = do
  sock <- socket AF_INET Stream defaultProtocol
  setSocketOption sock ReuseAddr 1
  bind sock (SockAddrInet port (tupleToHostAddress (127, 0, 0, 1)))
  listen sock 5
  forever $ do
    (conn, _peer) <- accept sock
    void (forkIO (serveConnection conn handler))


{- | Repeatedly read framed messages from a connection, respond, and
close the connection once the peer disconnects.
-}
serveConnection :: Socket -> (ByteString -> IO (Maybe ByteString)) -> IO ()
serveConnection conn handler = loop
 where
  loop = do
    mMsg <- recvFramed conn
    case mMsg of
      Nothing -> close conn
      Just msg -> do
        mResp <- handler msg
        case mResp of
          Nothing -> pure ()
          Just resp -> sendFramed conn resp
        loop
