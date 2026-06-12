{- | Combines parsing and response building into the single black-box
contract used by the listener modules.
-}
module DNS.Pipeline
  ( handleMessage
  )
where

import DNS.Builder (buildNXDomain)
import DNS.Parser (parseQuery)
import Data.ByteString (ByteString)


{- | Decode a raw query message and build its NXDOMAIN response.

'Nothing' means the message could not be parsed and should be
dropped (no response sent).
-}
handleMessage :: ByteString -> Maybe ByteString
handleMessage = either (const Nothing) (Just . buildNXDomain) . parseQuery
