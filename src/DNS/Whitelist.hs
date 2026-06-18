{-# LANGUAGE OverloadedStrings #-}

{- | Pure whitelist matching: a hard-coded, normalized set of allowed
names, matched against a query's label list by exact or
suffix/subdomain match (master reference §8.1, §8.2). File-based
loading is Milestone 5 — for now the allowed names live directly in
this module's source.
-}
module DNS.Whitelist
  ( isAllowed
  )
where

import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.List (isPrefixOf)
import Data.Word (Word8)


-- | The hard-coded, already-normalized (lowercase) allowed names.
allowedEntries :: [[ByteString]]
allowedEntries = [["example", "com"], ["google", "com"], ["haskell", "org"]]


{- | Does the (possibly mixed-case) query label list match the
whitelist, either exactly or as a subdomain of an allowed entry
(master reference §8.1 modes 1 and 2)?
-}
isAllowed :: [ByteString] -> Bool
isAllowed query = any (isSuffixMatch normalized) allowedEntries
 where
  normalized = map normalizeLabel query


{- | Is @entry@'s label list a suffix of @query@'s, comparing whole
labels (never substrings)? Reversing both lists turns "entry is a
suffix of query" into the more directly expressible "entry is a
prefix of query", which also covers the exact-match case (entry ==
query) for free.
-}
isSuffixMatch :: [ByteString] -> [ByteString] -> Bool
isSuffixMatch query entry = reverse entry `isPrefixOf` reverse query


-- | Lowercase ASCII A-Z only; every other octet is untouched (master reference §2.5).
normalizeLabel :: ByteString -> ByteString
normalizeLabel = BS.map toLowerAscii


toLowerAscii :: Word8 -> Word8
toLowerAscii w
  | w >= 0x41 && w <= 0x5A = w + 0x20
  | otherwise = w
