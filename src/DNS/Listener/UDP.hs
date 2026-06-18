-- | UDP transport for the DNS pipeline.
module DNS.Listener.UDP
  ( runUDP
  )
where

import Control.Concurrent.Async (async)
import Control.Monad (forever, void)
import Data.ByteString (ByteString)
import Network.Socket
import Network.Socket.ByteString (recvFrom, sendTo)


{- | Bind a UDP socket on @127.0.0.1@ at the given port and answer
each datagram using the given handler. If the handler returns
'Nothing', no response is sent for that datagram. Each datagram is
handled in its own lightweight thread, so one client's in-flight
forward (which can take several seconds, see 'DNS.Forwarder') never
stalls another client's queries.
-}
runUDP :: PortNumber -> (ByteString -> IO (Maybe ByteString)) -> IO ()
runUDP port handler = do
  sock <- socket AF_INET Datagram defaultProtocol
  bind sock (SockAddrInet port (tupleToHostAddress (127, 0, 0, 1)))
  forever $ do
    (msg, clientAddr) <- recvFrom sock 65535
    void $ async $ do
      mResponse <- handler msg
      case mResponse of
        Nothing -> pure ()
        Just response -> void (sendTo sock response clientAddr)
