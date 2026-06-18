{- | Shared 2-byte big-endian length-prefix framing (RFC 1035 §4.2.2 /
master reference §7.1), used on both TCP legs: 'DNS.Listener.TCP' frames
the client-facing connection, 'DNS.Forwarder' frames the proxy's own TCP
connection to an upstream resolver. The framing algorithm is identical on
both legs, so it lives here once rather than being duplicated.
-}
module DNS.Framing
  ( recvFramed
  , sendFramed
  )
where

import Data.Bits (shiftL, shiftR, (.&.), (.|.))
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Network.Socket (Socket)
import Network.Socket.ByteString (recv, sendAll)


{- | Read one length-prefixed message from a socket. 'Nothing' if the
connection closes before a complete message (the 2-byte length prefix,
or the body it announces) has been read.
-}
recvFramed :: Socket -> IO (Maybe ByteString)
recvFramed sock = do
  mLenBytes <- recvExactly sock 2
  case mLenBytes of
    Nothing -> pure Nothing
    Just lenBytes -> recvExactly sock (lengthFromPrefix lenBytes)


-- | Write one message to a socket with its 2-byte length prefix.
sendFramed :: Socket -> ByteString -> IO ()
sendFramed sock msg = sendAll sock (lengthPrefix msg <> msg)


lengthPrefix :: ByteString -> ByteString
lengthPrefix bs =
  let n = BS.length bs
   in BS.pack [fromIntegral (n `shiftR` 8), fromIntegral (n .&. 0xFF)]


lengthFromPrefix :: ByteString -> Int
lengthFromPrefix lenBytes =
  (fromIntegral (BS.index lenBytes 0) `shiftL` 8)
    .|. fromIntegral (BS.index lenBytes 1)


{- | Read exactly @n@ bytes from a socket, looping over 'recv' as
needed. Returns 'Nothing' if the connection closes before @n@ bytes
are read.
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
