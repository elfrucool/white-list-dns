{- | TCP transport for the DNS pipeline.

Each message is framed with a 2-byte big-endian length prefix
(RFC 1035 §4.2.2 / master reference §7.1).
-}
module DNS.Listener.TCP
  ( runTCP
  )
where

import Control.Concurrent (forkIO)
import Control.Monad (forever, void)
import Data.Bits (shiftL, shiftR, (.&.), (.|.))
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Network.Socket
import Network.Socket.ByteString (recv, sendAll)


{- | Bind a TCP socket on @127.0.0.1@ at the given port and answer
each length-framed message using the given handler. If the handler
returns 'Nothing' for a message, no response is written for it but
the connection is kept open for subsequent messages.
-}
runTCP :: PortNumber -> (ByteString -> Maybe ByteString) -> IO ()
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
serveConnection :: Socket -> (ByteString -> Maybe ByteString) -> IO ()
serveConnection conn handler = loop
 where
  loop = do
    mLenBytes <- recvExactly conn 2
    case mLenBytes of
      Nothing -> close conn
      Just lenBytes -> do
        let n =
              (fromIntegral (BS.index lenBytes 0) `shiftL` 8)
                .|. fromIntegral (BS.index lenBytes 1)
                :: Int
        mMsg <- recvExactly conn n
        case mMsg of
          Nothing -> close conn
          Just msg -> do
            case handler msg of
              Nothing -> pure ()
              Just resp -> sendAll conn (lengthPrefix resp <> resp)
            loop

  lengthPrefix resp =
    let n = BS.length resp
     in BS.pack [fromIntegral (n `shiftR` 8), fromIntegral (n .&. 0xFF)]


{- | Read exactly @n@ bytes from a socket, looping over 'recv' as
needed. Returns 'Nothing' if the connection closes before @n@
bytes are read.
-}
recvExactly :: Socket -> Int -> IO (Maybe ByteString)
recvExactly sock n = go BS.empty
 where
  go acc
    | BS.length acc == n = pure (Just acc)
    | otherwise = do
        chunk <- recv sock (n - BS.length acc)
        if BS.null chunk
          then pure Nothing
          else go (acc <> chunk)
