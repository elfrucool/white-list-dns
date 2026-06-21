{-# LANGUAGE OverloadedStrings #-}

{- | Whitelist matching against a set of allowed names, loaded once from a
plain-text file at startup (master reference §8.1-§8.5). A name matches
either exactly-or-as-a-subdomain (a plain entry, e.g. @example.com@) or
as-a-subdomain-only (a leading-dot entry, e.g. @.allowed.org@, which does
not match the bare name @allowed.org@ itself).
-}
module DNS.Whitelist
  ( Matcher
  , WhitelistError (..)
  , renderWhitelistError
  , loadWhitelistFile
  , parseWhitelist
  , isAllowed
  )
where

import Control.Exception (IOException, try)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BS8
import Data.List (isPrefixOf)
import Data.Maybe (catMaybes)
import Data.Word (Word8)


-- | Whether a whitelist entry also matches the bare name itself.
data MatchMode
  = ExactOrSubdomain
  | SubdomainOnly
  deriving (Show, Eq)


-- | A single parsed, already-normalized (lowercase) whitelist entry.
data Entry = Entry
  { entryLabels :: [ByteString]
  , entryMode :: MatchMode
  }
  deriving (Show, Eq)


-- | The set of entries loaded from a whitelist file, ready to match queries against.
newtype Matcher = Matcher [Entry]
  deriving (Show, Eq)


-- | Why a whitelist file failed to load (master reference §8.5 load-or-refuse).
data WhitelistError
  = WhitelistFileUnreadable FilePath
  | WhitelistInvalidEntry FilePath Int String
  deriving (Show, Eq)


renderWhitelistError :: WhitelistError -> String
renderWhitelistError (WhitelistFileUnreadable path) = "cannot read whitelist file: " <> path
renderWhitelistError (WhitelistInvalidEntry path lineNo msg) =
  path <> ":" <> show lineNo <> ": " <> msg


{- | Load and validate a whitelist file, refusing (returning 'Left') on a
missing/unreadable file or any malformed entry, naming the offending line.
Tolerates 'CRLF' line endings and a leading UTF-8 BOM.
-}
loadWhitelistFile :: FilePath -> IO (Either WhitelistError Matcher)
loadWhitelistFile path = do
  result <- try (BS.readFile path) :: IO (Either IOException ByteString)
  pure $ case result of
    Left _ -> Left (WhitelistFileUnreadable path)
    Right contents -> parseWhitelist path contents


{- | Pure parser behind 'loadWhitelistFile', exported so its line-oriented
parsing/validation logic can be unit-tested directly against in-memory
content; @path@ is used only to label diagnostics.
-}
parseWhitelist :: FilePath -> ByteString -> Either WhitelistError Matcher
parseWhitelist path contents =
  Matcher . catMaybes <$> traverse parseNumberedLine numberedLines
 where
  numberedLines = zip [1 :: Int ..] (BS8.split '\n' (stripBOM contents))

  parseNumberedLine (lineNo, rawLine) =
    case parseLine (trim (stripCR rawLine)) of
      Left err -> Left (WhitelistInvalidEntry path lineNo err)
      Right entry -> Right entry

  parseLine line
    | BS.null line = Right Nothing
    | BS.head line == hashChar = Right Nothing
    | otherwise = Just <$> parseEntry line


bomPrefix :: ByteString
bomPrefix = BS.pack [0xEF, 0xBB, 0xBF]


stripBOM :: ByteString -> ByteString
stripBOM s
  | bomPrefix `BS.isPrefixOf` s = BS.drop (BS.length bomPrefix) s
  | otherwise = s


stripCR :: ByteString -> ByteString
stripCR s
  | not (BS.null s) && BS.last s == carriageReturn = BS.init s
  | otherwise = s


trim :: ByteString -> ByteString
trim = BS8.dropWhileEnd isSpaceChar . BS8.dropWhile isSpaceChar
 where
  isSpaceChar c = c == ' ' || c == '\t'


hashChar, periodChar, carriageReturn :: Word8
hashChar = 0x23
periodChar = 0x2E
carriageReturn = 0x0D


-- | Parse one non-blank, non-comment, already-trimmed line into an 'Entry'.
parseEntry :: ByteString -> Either String Entry
parseEntry raw
  | null labels = Left "empty domain name"
  | any BS.null labels = Left "empty label (e.g. consecutive dots)"
  | Just badLabel <- findTooLong labels =
      Left ("label exceeds 63 octets: " <> BS8.unpack badLabel)
  | wireLength labels > 255 = Left "name exceeds 255 octets total"
  | otherwise = Right (Entry labels mode)
 where
  withoutTrailingDot
    | not (BS.null raw) && BS.last raw == periodChar = BS.init raw
    | otherwise = raw

  (mode, withoutLeadingDot)
    | not (BS.null withoutTrailingDot) && BS.head withoutTrailingDot == periodChar =
        (SubdomainOnly, BS.drop 1 withoutTrailingDot)
    | otherwise = (ExactOrSubdomain, withoutTrailingDot)

  labels = map normalizeLabel (BS8.split '.' withoutLeadingDot)

  findTooLong = foldr (\l acc -> if BS.length l > 63 then Just l else acc) Nothing

  wireLength ls = sum (map ((+ 1) . BS.length) ls) + 1


{- | Does the (possibly mixed-case) query label list match the whitelist,
either exactly or as a subdomain of a plain entry, or only as a subdomain
of a leading-dot entry (master reference §8.1 modes 1 and 2)?
-}
isAllowed :: Matcher -> [ByteString] -> Bool
isAllowed (Matcher entries) query = any (matchesEntry normalized) entries
 where
  normalized = map normalizeLabel query

  matchesEntry q (Entry entryLs ExactOrSubdomain) = isSuffixMatch q entryLs
  matchesEntry q (Entry entryLs SubdomainOnly) =
    isSuffixMatch q entryLs && length q > length entryLs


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
