{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Concurrent.STM (newTVarIO)
import Control.Exception (bracket)
import DNS.Builder (buildBADVERS, buildFORMERR, buildNOTIMP, buildNXDomain, buildServFail)
import DNS.Config (CliArgs, Config (..), ConfigError (..), cliParserInfo, loadConfig)
import DNS.Forwarder (ForwarderConfig (..), Transport (..), forward, newIdCounter)
import DNS.Parser
import DNS.Pipeline (handleMessage)
import DNS.Whitelist (Matcher, isAllowed, loadWhitelistFile, parseWhitelist)
import Data.Bits (shiftR, (.&.), (.|.))
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.IORef (IORef, modifyIORef, newIORef, readIORef, writeIORef)
import Data.Word (Word16, Word8)
import Network.Socket (HostName, PortNumber)
import Options.Applicative (ParserResult (..), defaultPrefs, execParserPure)
import System.Directory (getTemporaryDirectory, removeFile)
import Test.Tasty
import Test.Tasty.HUnit
import Test.Tasty.QuickCheck qualified as QC


-- Test vectors (master reference §12)

-- | Q1: valid A/IN query for "example.com", ID 0x1234, RD=1.
q1 :: ByteString
q1 =
  BS.pack
    [ 0x12
    , 0x34
    , 0x01
    , 0x00
    , 0x00
    , 0x01
    , 0x00
    , 0x00
    , 0x00
    , 0x00
    , 0x00
    , 0x00
    , 0x07
    , 0x65
    , 0x78
    , 0x61
    , 0x6D
    , 0x70
    , 0x6C
    , 0x65
    , 0x03
    , 0x63
    , 0x6F
    , 0x6D
    , 0x00
    , 0x00
    , 0x01
    , 0x00
    , 0x01
    ]


-- | R1-NX: NXDOMAIN response to Q1 per §4.4.
r1nx :: ByteString
r1nx =
  BS.pack
    [ 0x12
    , 0x34
    , 0x81
    , 0x03
    , 0x00
    , 0x01
    , 0x00
    , 0x00
    , 0x00
    , 0x00
    , 0x00
    , 0x00
    , 0x07
    , 0x65
    , 0x78
    , 0x61
    , 0x6D
    , 0x70
    , 0x6C
    , 0x65
    , 0x03
    , 0x63
    , 0x6F
    , 0x6D
    , 0x00
    , 0x00
    , 0x01
    , 0x00
    , 0x01
    ]


{- | The 11-byte EDNS(0) OPT echo (master reference §5.4), with the
given EXTENDED-RCODE byte (0x00 normally, 0x01 for BADVERS).
-}
optBytes :: Word8 -> ByteString
optBytes extRcode =
  BS.pack [0x00, 0x00, 0x29, 0x04, 0xD0, extRcode, 0x00, 0x00, 0x00, 0x00, 0x00]


-- | Q1E: Q1 with EDNS(0), ARCOUNT=1, OPT VERSION=0 (master reference §12).
q1E :: ByteString
q1E = BS.concat [BS.take 10 q1, BS.pack [0x00, 0x01], BS.drop 12 q1, optBytes 0x00]


-- | NXDOMAIN response to Q1E: R1-NX with ARCOUNT=1 and the OPT echo appended.
r1nxWithOpt :: ByteString
r1nxWithOpt = BS.concat [BS.take 10 r1nx, BS.pack [0x00, 0x01], BS.drop 12 r1nx, optBytes 0x00]


{- | SERVFAIL placeholder response to Q1 (master reference §9.1 step
6): same as R1-NX with the RCODE nibble changed from 3 to 2, since
"example.com" is whitelisted by this milestone.
-}
r1ServFail :: ByteString
r1ServFail = BS.concat [BS.take 3 r1nx, BS.singleton 0x02, BS.drop 4 r1nx]


-- | SERVFAIL placeholder response to Q1E, with the OPT echoed.
r1ServFailWithOpt :: ByteString
r1ServFailWithOpt = BS.concat [BS.take 3 r1nxWithOpt, BS.singleton 0x02, BS.drop 4 r1nxWithOpt]


{- | Q2: valid A/IN query for "notexample.com", same ID/flags as Q1.
Not in the hard-coded whitelist — used to confirm non-whitelisted
names still get NXDOMAIN unchanged by this milestone.
-}
q2 :: ByteString
q2 =
  BS.concat
    [ BS.take 12 q1
    , label "notexample"
    , label "com"
    , BS.singleton 0x00
    , BS.pack [0x00, 0x01, 0x00, 0x01]
    ]
 where
  label l = BS.singleton (fromIntegral (BS.length l)) <> l


-- | NXDOMAIN response to Q2 (mirrors R1-NX's construction).
r2nx :: ByteString
r2nx =
  BS.concat
    [ BS.pack [0x12, 0x34, 0x81, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    , BS.drop 12 q2
    ]


-- | A message shorter than 12 bytes (header truncated).
shortMessage :: ByteString
shortMessage = BS.take 11 q1


-- | A 12-byte header-only message with QDCOUNT=1, but no question section.
headerOnlyQDCount1 :: ByteString
headerOnlyQDCount1 = BS.take 12 q1


{- | Q1 with the first label-length octet (0x07) replaced by 0x47
(top bits 01, a reserved label type).
-}
q1ReservedLabel :: ByteString
q1ReservedLabel =
  BS.concat [BS.take 12 q1, BS.singleton 0x47, BS.drop 13 q1]


-- | Q1 with OPCODE set to 2 (header byte 2 = 0x11).
q1Opcode2 :: ByteString
q1Opcode2 = BS.concat [BS.take 2 q1, BS.singleton 0x11, BS.drop 3 q1]


-- | NOTIMP response to 'q1Opcode2': OPCODE and RD copied, no OPT.
notimpResponse :: ByteString
notimpResponse = BS.concat [BS.take 2 q1Opcode2, BS.pack [0x91, 0x04], BS.drop 4 q1Opcode2]


-- | Q1 with QDCOUNT set to 2 (header bytes 4-5 = 0x00 0x02).
q1Qdcount2 :: ByteString
q1Qdcount2 = BS.concat [BS.take 4 q1, BS.pack [0x00, 0x02], BS.drop 6 q1]


{- | Q1E with QDCOUNT set to 2: still only one question on the wire,
but the header lies about the count, so the additional section
(and its OPT) is still where it's expected to be.
-}
q1EQdcount2 :: ByteString
q1EQdcount2 = BS.concat [BS.take 4 q1E, BS.pack [0x00, 0x02], BS.drop 6 q1E]


-- | FORMERR with no question echoed and no OPT (master reference §11 #10).
formErrNoQuestion :: ByteString
formErrNoQuestion =
  BS.pack [0x12, 0x34, 0x81, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]


-- | FORMERR with no question echoed, but the OPT carried over.
formErrWithOpt :: ByteString
formErrWithOpt =
  BS.concat
    [ BS.pack [0x12, 0x34, 0x81, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01]
    , optBytes 0x00
    ]


-- | Q1E with a second OPT record appended and ARCOUNT bumped to 2.
q1EDoubleOpt :: ByteString
q1EDoubleOpt =
  BS.concat [BS.take 10 q1, BS.pack [0x00, 0x02], BS.drop 12 q1, optBytes 0x00, optBytes 0x00]


-- | Q1 with ANCOUNT set to 1 (header bytes 6-7), abnormal for a query.
q1Ancount1 :: ByteString
q1Ancount1 = BS.concat [BS.take 6 q1, BS.pack [0x00, 0x01], BS.drop 8 q1]


-- | Q1E with the OPT VERSION byte (offset 35) set to 1.
q1EVersion1 :: ByteString
q1EVersion1 = BS.concat [BS.take 35 q1E, BS.singleton 0x01, BS.drop 36 q1E]


{- | BADVERS response to 'q1EVersion1': question echoed, OPT
EXTENDED-RCODE=0x01, VERSION reset to 0 (the proxy's own version).
-}
badversResponse :: ByteString
badversResponse =
  BS.concat
    [ BS.pack [0x12, 0x34, 0x81, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01]
    , BS.drop 12 q1
    , optBytes 0x01
    ]


{- | The whitelist content backing 'testMatcher', mirroring the three
hard-coded entries used before Milestone 5, plus a leading-dot
suffix-only entry exercised by the "suffix-only" test group below.
-}
testWhitelistContent :: ByteString
testWhitelistContent = "example.com\ngoogle.com\nhaskell.org\n.allowed.org\n"


testMatcher :: Matcher
testMatcher = case parseWhitelist "test-whitelist" testWhitelistContent of
  Right m -> m
  Left err -> error ("test whitelist content should parse, got " <> show err)


testIsAllowed :: [ByteString] -> Bool
testIsAllowed = isAllowed testMatcher


-- | Mirrors the upstream/timeout/retry values hard-coded before Milestone 5.
testForwarderConfig :: ForwarderConfig
testForwarderConfig =
  ForwarderConfig
    { forwarderUpstreams = [("8.8.8.8", 53), ("1.1.1.1", 53)]
    , forwarderTimeoutMicros = 2_000_000
    , forwarderRetries = 2
    }


-- | Parse argv with 'cliParserInfo', failing the test on any parse failure.
parseCliArgs :: [String] -> CliArgs
parseCliArgs args = case execParserPure defaultPrefs cliParserInfo args of
  Success cliArgs -> cliArgs
  _ -> error ("test CLI args should parse, got: " <> show args)


-- | Write @contents@ to a fresh file under the given name, run @action@, then remove it.
withConfigFile :: String -> String -> (FilePath -> IO a) -> IO a
withConfigFile name contents action =
  bracket
    ( do
        dir <- getTemporaryDirectory
        let path = dir <> "/white-list-dns-test-" <> name <> ".conf"
        writeFile path contents
        pure path
    )
    removeFile
    action


main :: IO ()
main = defaultMain tests


tests :: TestTree
tests =
  testGroup
    "white-list-dns"
    [ parserTests
    , builderTests
    , whitelistTests
    , pipelineTests
    , forwarderTests
    , configTests
    , propertyTests
    ]


configTests :: TestTree
configTests =
  testGroup
    "DNS.Config"
    [ testCase "config file alone, no CLI overrides"
        $ withConfigFile
          "happy"
          ( "port = 5300\n"
              <> "whitelist = /etc/white-list-dns/whitelist.txt\n"
              <> "upstream = 8.8.8.8:53\n"
              <> "upstream = 1.1.1.1:53\n"
              <> "timeout-seconds = 3\n"
              <> "retries = 2\n"
          )
        $ \path -> do
          result <- loadConfig (parseCliArgs ["--config", path])
          result
            @?= Right
              Config
                { configPort = 5300
                , configWhitelistPath = "/etc/white-list-dns/whitelist.txt"
                , configUpstreams = [("8.8.8.8", 53), ("1.1.1.1", 53)]
                , configTimeoutSeconds = 3
                , configRetries = 2
                }
    , testCase "comments, blank lines, and extra '=' whitespace are ignored"
        $ withConfigFile
          "comments"
          ( "# a comment\n"
              <> "\n"
              <> "port=5300\n"
              <> "  whitelist  =  /etc/wl.txt  \n"
              <> "upstream = 9.9.9.9:53\n"
              <> "timeout-seconds = 1\n"
              <> "retries = 0\n"
          )
        $ \path -> do
          result <- loadConfig (parseCliArgs ["--config", path])
          fmap configWhitelistPath result @?= Right "/etc/wl.txt"
    , testCase "bracketed IPv6 upstream parses host without brackets, port separately"
        $ withConfigFile
          "ipv6"
          ( "port = 53\n"
              <> "whitelist = /etc/wl.txt\n"
              <> "upstream = [::1]:53\n"
              <> "timeout-seconds = 1\n"
              <> "retries = 0\n"
          )
        $ \path -> do
          result <- loadConfig (parseCliArgs ["--config", path])
          fmap configUpstreams result @?= Right [("::1", 53)]
    , testCase "CLI --port overrides the config file's port"
        $ withConfigFile
          "port-override"
          ( "port = 5300\n"
              <> "whitelist = /etc/wl.txt\n"
              <> "upstream = 9.9.9.9:53\n"
              <> "timeout-seconds = 1\n"
              <> "retries = 0\n"
          )
        $ \path -> do
          result <- loadConfig (parseCliArgs ["--config", path, "--port", "5353"])
          fmap configPort result @?= Right 5353
    , testCase "CLI --upstream replaces, not merges, the config file's upstream list"
        $ withConfigFile
          "upstream-override"
          ( "port = 53\n"
              <> "whitelist = /etc/wl.txt\n"
              <> "upstream = 8.8.8.8:53\n"
              <> "upstream = 1.1.1.1:53\n"
              <> "timeout-seconds = 1\n"
              <> "retries = 0\n"
          )
        $ \path -> do
          result <- loadConfig (parseCliArgs ["--config", path, "--upstream", "9.9.9.9:53"])
          fmap configUpstreams result @?= Right [("9.9.9.9", 53)]
    , testCase "missing config file -> Left naming the path" $ do
        result <- loadConfig (parseCliArgs ["--config", "/nonexistent/white-list-dns.conf"])
        result @?= Left (ConfigFileUnreadable "/nonexistent/white-list-dns.conf")
    , testCase "unknown key -> Left naming the file and line" $
        withConfigFile "unknown-key" "port = 53\nbogus = nope\n" $ \path -> do
          result <- loadConfig (parseCliArgs ["--config", path])
          result @?= Left (ConfigFileInvalidLine path 2 "unknown config key: bogus")
    , testCase "malformed line (no '=') -> Left naming the file and line" $
        withConfigFile "malformed-line" "port 53\n" $ \path -> do
          result <- loadConfig (parseCliArgs ["--config", path])
          result @?= Left (ConfigFileInvalidLine path 1 "expected 'key = value'")
    , testCase "invalid port value -> Left naming the file and line" $
        withConfigFile "bad-port" "port = 99999\n" $ \path -> do
          result <- loadConfig (parseCliArgs ["--config", path])
          result @?= Left (ConfigFileInvalidLine path 1 "invalid port (expected 1-65535): \"99999\"")
    , testCase "missing required key (no port anywhere) -> Left ConfigMissingKey"
        $ withConfigFile
          "missing-port"
          ( "whitelist = /etc/wl.txt\n"
              <> "upstream = 9.9.9.9:53\n"
              <> "timeout-seconds = 1\n"
              <> "retries = 0\n"
          )
        $ \path -> do
          result <- loadConfig (parseCliArgs ["--config", path])
          result @?= Left (ConfigMissingKey "port")
    , testCase "the shipped docs/white-list-dns.conf.example loads and matches its documented defaults" $ do
        result <- loadConfig (parseCliArgs ["--config", "docs/white-list-dns.conf.example"])
        result
          @?= Right
            Config
              { configPort = 53
              , configWhitelistPath = "./whitelist.txt"
              , configUpstreams =
                  [ ("8.8.8.8", 53)
                  , ("1.1.1.1", 53)
                  , ("2001:4860:4860::8888", 53)
                  , ("2606:4700:4700::1111", 53)
                  ]
              , configTimeoutSeconds = 2
              , configRetries = 2
              }
    ]


whitelistTests :: TestTree
whitelistTests =
  testGroup
    "DNS.Whitelist"
    [ testGroup
        "exact match"
        [ testCase "example.com" $ testIsAllowed ["example", "com"] @?= True
        , testCase "google.com" $ testIsAllowed ["google", "com"] @?= True
        , testCase "haskell.org" $ testIsAllowed ["haskell", "org"] @?= True
        , testCase "case-folded EXAMPLE.COM" $ testIsAllowed ["EXAMPLE", "COM"] @?= True
        , testCase "notexample.com is not allowed" $ testIsAllowed ["notexample", "com"] @?= False
        ]
    , testGroup
        "suffix/subdomain match"
        [ testCase "www.example.com" $ testIsAllowed ["www", "example", "com"] @?= True
        , testCase "api.google.com" $ testIsAllowed ["api", "google", "com"] @?= True
        , testCase "www.haskell.org" $ testIsAllowed ["www", "haskell", "org"] @?= True
        , testCase "evil.notexample.com is not allowed" $
            testIsAllowed ["evil", "notexample", "com"] @?= False
        ]
    , testGroup
        "leading-dot suffix-only entry (.allowed.org)"
        [ testCase "allowed.org itself is NOT allowed" $
            testIsAllowed ["allowed", "org"] @?= False
        , testCase "api.allowed.org is allowed" $
            testIsAllowed ["api", "allowed", "org"] @?= True
        ]
    , QC.testProperty "any plain entry, extended with extra labels, is allowed" $
        QC.forAll ((,) <$> QC.elements entries <*> genLabels) $ \(entry, extra) ->
          testIsAllowed (extra <> entry)
    , testGroup
        "loadWhitelistFile / parseWhitelist (master reference §12 Phase 4)"
        [ testCase "a trailing dot is equivalent to no trailing dot" $
            case parseWhitelist "t" "example.com.\n" of
              Left err -> assertFailure ("expected Right, got " <> show err)
              Right m -> isAllowed m ["example", "com"] @?= True
        , testCase "CRLF line endings + leading UTF-8 BOM load identically" $
            case parseWhitelist "t" (bom <> "example.com\r\n") of
              Left err -> assertFailure ("expected Right, got " <> show err)
              Right m -> isAllowed m ["example", "com"] @?= True
        , testCase "an empty label (bad..entry.com) is rejected, naming the line" $
            case parseWhitelist "t" "example.com\nbad..entry.com\n" of
              Left err -> show err @?= "WhitelistInvalidEntry \"t\" 2 \"empty label (e.g. consecutive dots)\""
              Right _ -> assertFailure "expected Left"
        , testCase "missing file -> Left naming the path" $ do
            result <- loadMissingFile
            case result of
              Left err -> show err @?= "WhitelistFileUnreadable \"/nonexistent/path/whitelist.txt\""
              Right _ -> assertFailure "expected Left"
        ]
    ]
 where
  entries = [["example", "com"], ["google", "com"], ["haskell", "org"]]
  bom = BS.pack [0xEF, 0xBB, 0xBF]
  loadMissingFile = loadWhitelistFile "/nonexistent/path/whitelist.txt"


parserTests :: TestTree
parserTests =
  testGroup
    "DNS.Parser"
    [ testGroup
        "header decoding"
        [ testCase "Q1 header fields" $
            case parseQuery q1 of
              Left err -> assertFailure ("expected Right, got Left " <> show err)
              Right pq -> do
                pqId pq @?= 0x1234
                pqRecursionDesired pq @?= True
                pqOpcode pq @?= 0
                pqQdcount pq @?= 1
        , testCase "message shorter than 12 bytes -> HeaderTruncated" $
            parseQuery shortMessage @?= Left HeaderTruncated
        ]
    , testGroup
        "question decoding"
        [ testCase "Q1 question fields" $
            case parseQuery q1 of
              Left err -> assertFailure ("expected Right, got Left " <> show err)
              Right pq -> do
                pqQName pq @?= ["example", "com"]
                pqQType pq @?= 1
                pqQClass pq @?= 1
                pqQuestionEnd pq @?= 29
        , testCase "12-byte header-only message, QDCOUNT=1 -> QuestionTruncated" $
            parseQuery headerOnlyQDCount1 @?= Left QuestionTruncated
        , testCase "reserved label type (0x47) -> ReservedLabelType" $
            parseQuery q1ReservedLabel @?= Left ReservedLabelType
        ]
    , testGroup
        "EDNS(0) OPT detection (scanAdditional)"
        [ testCase "Q1E has OPT with payload size 1232, version 0" $
            case parseQuery q1E of
              Left err -> assertFailure ("Q1E should parse, got " <> show err)
              Right pq ->
                scanAdditional (pqRawMessage pq) (pqQuestionEnd pq) (pqAncount pq) (pqNscount pq) (pqArcount pq)
                  @?= Right
                    ( Just
                        OptInfo
                          { optPayloadSize = 1232
                          , optVersion = 0
                          , optExtRcode = 0
                          , optDoBit = False
                          }
                    )
        , testCase "Q1 (no OPT) -> Nothing" $
            case parseQuery q1 of
              Left err -> assertFailure ("Q1 should parse, got " <> show err)
              Right pq ->
                scanAdditional (pqRawMessage pq) (pqQuestionEnd pq) (pqAncount pq) (pqNscount pq) (pqArcount pq)
                  @?= Right Nothing
        , testCase "Q1E with VERSION=1 -> OptInfo with version 1" $
            case parseQuery q1EVersion1 of
              Left err -> assertFailure ("q1EVersion1 should parse, got " <> show err)
              Right pq ->
                scanAdditional (pqRawMessage pq) (pqQuestionEnd pq) (pqAncount pq) (pqNscount pq) (pqArcount pq)
                  @?= Right
                    ( Just
                        OptInfo
                          { optPayloadSize = 1232
                          , optVersion = 1
                          , optExtRcode = 0
                          , optDoBit = False
                          }
                    )
        , testCase "two OPT records -> MultipleOPT" $
            case parseQuery q1EDoubleOpt of
              Left err -> assertFailure ("q1EDoubleOpt should parse, got " <> show err)
              Right pq ->
                scanAdditional (pqRawMessage pq) (pqQuestionEnd pq) (pqAncount pq) (pqNscount pq) (pqArcount pq)
                  @?= Left MultipleOPT
        , testCase "ANCOUNT=1 in a query -> NonEmptyAnswerSection" $
            case parseQuery q1Ancount1 of
              Left err -> assertFailure ("q1Ancount1 should parse, got " <> show err)
              Right pq ->
                scanAdditional (pqRawMessage pq) (pqQuestionEnd pq) (pqAncount pq) (pqNscount pq) (pqArcount pq)
                  @?= Left NonEmptyAnswerSection
        ]
    ]


builderTests :: TestTree
builderTests =
  testGroup
    "DNS.Builder"
    [ testCase "buildNXDomain Q1 == R1-NX" $
        case parseQuery q1 of
          Left err -> assertFailure ("Q1 should parse, got " <> show err)
          Right pq -> buildNXDomain pq Nothing @?= r1nx
    , testCase "R1-NX round-trips through parseQuery" $
        case parseQuery r1nx of
          Left err -> assertFailure ("R1-NX should parse, got " <> show err)
          Right _ -> pure ()
    , testCase "buildNXDomain Q1E (with OPT) == R1-NX with OPT" $
        case parseQuery q1E of
          Left err -> assertFailure ("Q1E should parse, got " <> show err)
          Right pq ->
            buildNXDomain pq (Just (OptInfo 1232 0 0 False)) @?= r1nxWithOpt
    , testCase "buildNOTIMP copies OPCODE and RD" $
        case parseQuery q1Opcode2 of
          Left err -> assertFailure ("q1Opcode2 should parse, got " <> show err)
          Right pq -> buildNOTIMP pq Nothing @?= notimpResponse
    , testCase "buildFORMERR with no OPT" $
        buildFORMERR 0x1234 True Nothing @?= formErrNoQuestion
    , testCase "buildFORMERR with OPT echoed" $
        buildFORMERR 0x1234 True (Just (OptInfo 1232 0 0 False)) @?= formErrWithOpt
    , testCase "buildBADVERS echoes question, OPT EXTENDED-RCODE=1" $
        case parseQuery q1EVersion1 of
          Left err -> assertFailure ("q1EVersion1 should parse, got " <> show err)
          Right pq -> buildBADVERS pq @?= badversResponse
    , testCase "buildServFail Q1 == R1-ServFail" $
        case parseQuery q1 of
          Left err -> assertFailure ("Q1 should parse, got " <> show err)
          Right pq -> buildServFail pq Nothing @?= r1ServFail
    , testCase "R1-ServFail round-trips through parseQuery" $
        case parseQuery r1ServFail of
          Left err -> assertFailure ("R1-ServFail should parse, got " <> show err)
          Right _ -> pure ()
    , testCase "buildServFail Q1E (with OPT) == R1-ServFail with OPT" $
        case parseQuery q1E of
          Left err -> assertFailure ("Q1E should parse, got " <> show err)
          Right pq ->
            buildServFail pq (Just (OptInfo 1232 0 0 False)) @?= r1ServFailWithOpt
    , testCase "R1-ServFail with OPT round-trips through parseQuery" $
        case parseQuery r1ServFailWithOpt of
          Left err -> assertFailure ("R1-ServFail with OPT should parse, got " <> show err)
          Right _ -> pure ()
    ]


{- | A 'Forward' stub that must not be called: used for every test case
that decides on a non-'SendAllowed' branch, where 'DNS.Pipeline.buildResponse'
never invokes its 'Forward' argument.
-}
unusedForward :: ParsedQuery -> Maybe OptInfo -> ByteString -> IO ByteString
unusedForward _ _ _ = error "forward should not be called for this decision"


pipelineTests :: TestTree
pipelineTests =
  testGroup
    "DNS.Pipeline"
    [ {- example.com is whitelisted, so Q1/Q1E now hit the 'SendAllowed'
      branch and call the supplied 'Forward'. These tests script it to
      return the same SERVFAIL bytes Milestone 3 hard-coded, to confirm
      handleMessage relays whatever 'Forward' returns unchanged; real
      forwarding behavior is covered by 'forwarderTests' below.
      -}
      testCase "handleMessage Q1 relays whatever the forwarder returns" $ do
        result <- handleMessage testIsAllowed (\_ _ _ -> pure r1ServFail) q1
        result @?= Just r1ServFail
    , testCase "handleMessage Q1E relays whatever the forwarder returns" $ do
        result <- handleMessage testIsAllowed (\_ _ _ -> pure r1ServFailWithOpt) q1E
        result @?= Just r1ServFailWithOpt
    , testCase "handleMessage Q2 (notexample.com, not whitelisted) == Just R2-NX" $ do
        result <- handleMessage testIsAllowed unusedForward q2
        result @?= Just r2nx
    , testCase "handleMessage 11-byte garbage == Nothing" $ do
        result <- handleMessage testIsAllowed unusedForward shortMessage
        result @?= Nothing
    , testCase "handleMessage 12-byte header-only == FORMERR, no question" $ do
        result <- handleMessage testIsAllowed unusedForward headerOnlyQDCount1
        result @?= Just formErrNoQuestion
    , testCase "handleMessage Q1 with reserved label type == FORMERR, no question" $ do
        result <- handleMessage testIsAllowed unusedForward q1ReservedLabel
        result @?= Just formErrNoQuestion
    , -- OPCODE gate runs before the whitelist check, so even though
      -- q1Opcode2's QNAME (example.com) is whitelisted, it still gets NOTIMP.
      testCase "handleMessage OPCODE=2 == NOTIMP (gate beats whitelist)" $ do
        result <- handleMessage testIsAllowed unusedForward q1Opcode2
        result @?= Just notimpResponse
    , testCase "handleMessage QDCOUNT=2 == FORMERR, no question, no OPT" $ do
        result <- handleMessage testIsAllowed unusedForward q1Qdcount2
        result @?= Just formErrNoQuestion
    , testCase "handleMessage QDCOUNT=2 with OPT == FORMERR with OPT echoed" $ do
        result <- handleMessage testIsAllowed unusedForward q1EQdcount2
        result @?= Just formErrWithOpt
    , testCase "handleMessage double OPT == FORMERR, no question, no OPT" $ do
        result <- handleMessage testIsAllowed unusedForward q1EDoubleOpt
        result @?= Just formErrNoQuestion
    , testCase "handleMessage ANCOUNT=1 == FORMERR, no question, no OPT" $ do
        result <- handleMessage testIsAllowed unusedForward q1Ancount1
        result @?= Just formErrNoQuestion
    , testCase "handleMessage EDNS VERSION=1 == BADVERS" $ do
        result <- handleMessage testIsAllowed unusedForward q1EVersion1
        result @?= Just badversResponse
    , testCase "handleMessage Q1 forwards via DNS.Forwarder.forward and relays the upstream reply" $ do
        idCounter <- newIdCounter
        let upstreamReply = makeReply 0x0000 False q1
        (transport, _, _) <- fakeTransport [UdpReply upstreamReply] []
        result <- handleMessage testIsAllowed (forward idCounter transport testForwarderConfig) q1
        result @?= Just (makeReply 0x1234 False q1)
    , testCase "two different IsAllowed predicates disagree on the same query" $ do
        let alwaysForward _ _ _ = pure r1ServFail
        allowAllResult <- handleMessage (const True) alwaysForward q2
        allowNoneResult <- handleMessage (const False) unusedForward q2
        allowAllResult @?= Just r1ServFail
        allowNoneResult @?= Just r2nx
    ]


-- DNS.Forwarder tests, against a fake (no real sockets) 'Transport'.

-- | A scripted outcome for one call to a fake 'Transport's 'udpAttempt'.
data UdpOutcome = UdpTimeout | UdpReply ByteString


-- | A scripted outcome for one call to a fake 'Transport's 'tcpAttempt'.
data TcpOutcome = TcpTimeout | TcpReply ByteString


{- | Build a fake 'Transport' from a scripted sequence of UDP and TCP
outcomes (consumed one per call, via an 'IORef'-backed counter), and
return logs of which (host, port) each leg was called with, so tests
can assert call counts and attempt targets. The fake transport itself
applies the caller's match predicate to a scripted 'UdpReply' (rather
than unconditionally returning it), so tests can distinguish real
matching from "always returns whatever's scripted".
-}
fakeTransport
  :: [UdpOutcome]
  -> [TcpOutcome]
  -> IO (Transport, IORef [(HostName, PortNumber)], IORef [(HostName, PortNumber)])
fakeTransport udpScript tcpScript = do
  udpScriptRef <- newIORef udpScript
  tcpScriptRef <- newIORef tcpScript
  udpCallsRef <- newIORef []
  tcpCallsRef <- newIORef []
  let transport =
        Transport
          { udpAttempt = \host port _query isMatch -> do
              modifyIORef udpCallsRef (++ [(host, port)])
              outcomes <- readIORef udpScriptRef
              case outcomes of
                [] -> pure Nothing
                (o : os) -> do
                  writeIORef udpScriptRef os
                  pure $ case o of
                    UdpTimeout -> Nothing
                    UdpReply bytes -> if isMatch bytes then Just bytes else Nothing
          , tcpAttempt = \host port _query -> do
              modifyIORef tcpCallsRef (++ [(host, port)])
              outcomes <- readIORef tcpScriptRef
              case outcomes of
                [] -> pure Nothing
                (o : os) -> do
                  writeIORef tcpScriptRef os
                  pure $ case o of
                    TcpTimeout -> Nothing
                    TcpReply bytes -> Just bytes
          }
  pure (transport, udpCallsRef, tcpCallsRef)


{- | Turn a query message into a same-question "reply": set the ID and
QR=1 (and TC, if requested); the question section (and everything
else) is left as in the original query.
-}
makeReply :: Word16 -> Bool -> ByteString -> ByteString
makeReply newId tc query =
  BS.concat
    [ word16BEBytes newId
    , BS.singleton (0x80 .|. (if tc then 0x02 else 0x00))
    , BS.singleton 0x00
    , BS.drop 4 query
    ]


{- | Like 'makeReply', but also corrupts the question's QTYPE (the two
bytes before QCLASS at the very end of an OPT-less message like 'q1')
so the response-matching predicate's question check fails even though
the ID matches — simulating a stale/spoofed reply for a different
question carrying the same outgoing ID.
-}
makeMismatchedReply :: Word16 -> ByteString -> ByteString
makeMismatchedReply newId query =
  let withId = makeReply newId False query
      qtypeOffset = BS.length withId - 4
   in BS.concat [BS.take qtypeOffset withId, word16BEBytes 99, BS.drop (qtypeOffset + 2) withId]


forwarderTests :: TestTree
forwarderTests =
  testGroup
    "DNS.Forwarder"
    [ testCase "first attempt succeeds: relayed reply, ID restored, called once" $
        withQ1Parsed $ \pq -> do
          idCounter <- newIdCounter
          let reply = makeReply 0x0000 False q1
          (transport, udpCallsRef, tcpCallsRef) <- fakeTransport [UdpReply reply] []
          result <- forward idCounter transport testForwarderConfig pq Nothing q1
          result @?= makeReply (pqId pq) False q1
          udpCalls <- readIORef udpCallsRef
          length udpCalls @?= 1
          tcpCalls <- readIORef tcpCallsRef
          tcpCalls @?= []
    , testCase "first attempt times out, second succeeds on the other upstream" $
        withQ1Parsed $ \pq -> do
          idCounter <- newIdCounter
          let reply = makeReply 0x0000 False q1
          (transport, udpCallsRef, _) <- fakeTransport [UdpTimeout, UdpReply reply] []
          result <- forward idCounter transport testForwarderConfig pq Nothing q1
          result @?= makeReply (pqId pq) False q1
          udpCalls <- readIORef udpCallsRef
          udpCalls @?= [("8.8.8.8", 53), ("1.1.1.1", 53)]
    , testCase "all three attempts (U0,U1,U0) time out -> SERVFAIL" $
        withQ1Parsed $ \pq -> do
          idCounter <- newIdCounter
          (transport, udpCallsRef, _) <- fakeTransport [UdpTimeout, UdpTimeout, UdpTimeout] []
          result <- forward idCounter transport testForwarderConfig pq Nothing q1
          result @?= buildServFail pq Nothing
          udpCalls <- readIORef udpCallsRef
          udpCalls @?= [("8.8.8.8", 53), ("1.1.1.1", 53), ("8.8.8.8", 53)]
    , testCase "a reply with mismatched question is treated as no match" $
        withQ1Parsed $ \pq -> do
          idCounter <- newIdCounter
          let wrongReply = makeMismatchedReply 0x0000 q1
              rightReply = makeReply 0x0000 False q1
          (transport, udpCallsRef, _) <- fakeTransport [UdpReply wrongReply, UdpReply rightReply] []
          result <- forward idCounter transport testForwarderConfig pq Nothing q1
          result @?= makeReply (pqId pq) False q1
          udpCalls <- readIORef udpCallsRef
          length udpCalls @?= 2
    , testCase "TC=1 UDP reply triggers TCP retry to the same upstream" $
        withQ1Parsed $ \pq -> do
          idCounter <- newIdCounter
          let truncatedReply = makeReply 0x0000 True q1
              tcpReply = makeReply 0x0000 False q1
          (transport, udpCallsRef, tcpCallsRef) <- fakeTransport [UdpReply truncatedReply] [TcpReply tcpReply]
          result <- forward idCounter transport testForwarderConfig pq Nothing q1
          result @?= makeReply (pqId pq) False q1
          udpCalls <- readIORef udpCallsRef
          tcpCalls <- readIORef tcpCallsRef
          tcpCalls @?= udpCalls
    , testCase "TC=1 then TCP failure -> SERVFAIL, no further UDP attempts" $
        withQ1Parsed $ \pq -> do
          idCounter <- newIdCounter
          let truncatedReply = makeReply 0x0000 True q1
              wouldMatchOnRetry = makeReply 0x0001 False q1
          (transport, udpCallsRef, tcpCallsRef) <-
            fakeTransport [UdpReply truncatedReply, UdpReply wouldMatchOnRetry] [TcpTimeout]
          result <- forward idCounter transport testForwarderConfig pq Nothing q1
          result @?= buildServFail pq Nothing
          udpCalls <- readIORef udpCallsRef
          length udpCalls @?= 1
          tcpCalls <- readIORef tcpCallsRef
          length tcpCalls @?= 1
    , testCase "TC=0 reply never triggers a TCP attempt" $
        withQ1Parsed $ \pq -> do
          idCounter <- newIdCounter
          let reply = makeReply 0x0000 False q1
          (transport, _, tcpCallsRef) <- fakeTransport [UdpReply reply] []
          _ <- forward idCounter transport testForwarderConfig pq Nothing q1
          tcpCalls <- readIORef tcpCallsRef
          tcpCalls @?= []
    , testCase "outgoing ID is rewritten, original ID restored on the relayed reply" $
        withQ1Parsed $ \pq -> do
          idCounter <- newIdCounter
          (transport, sentIdsRef) <- echoingTransport
          result <- forward idCounter transport testForwarderConfig pq Nothing q1
          sentIds <- readIORef sentIdsRef
          sentIds @?= [0x0000]
          BS.take 2 result @?= BS.take 2 q1
    , testCase "wraparound: counter wraps from 65535 to 0 across calls" $
        withQ1Parsed $ \pq -> do
          idCounter <- newTVarIO 65535
          (transport, sentIdsRef) <- echoingTransport
          _ <- forward idCounter transport testForwarderConfig pq Nothing q1
          _ <- forward idCounter transport testForwarderConfig pq Nothing q1
          sentIds <- readIORef sentIdsRef
          sentIds @?= [65535, 0]
    , QC.testProperty "each forwarded query gets a rewritten ID distinct from the previous" $
        QC.forAll (QC.choose (0, 65535) :: QC.Gen Word16) $ \start ->
          QC.ioProperty $
            withQ1ParsedIO $ \pq -> do
              idCounter <- newTVarIO start
              (transport, sentIdsRef) <- echoingTransport
              _ <- forward idCounter transport testForwarderConfig pq Nothing q1
              _ <- forward idCounter transport testForwarderConfig pq Nothing q1
              sentIds <- readIORef sentIdsRef
              pure (sentIds == [start, start + 1])
    ]
 where
  withQ1Parsed :: (ParsedQuery -> Assertion) -> Assertion
  withQ1Parsed k = withQ1ParsedIO k

  withQ1ParsedIO :: (ParsedQuery -> IO a) -> IO a
  withQ1ParsedIO k = case parseQuery q1 of
    Left err -> error ("q1 should parse, got " <> show err)
    Right pq -> k pq

  -- \| A 'Transport' that always matches and echoes back whatever ID was
  -- sent, recording every ID it was asked to send.
  echoingTransport :: IO (Transport, IORef [Word16])
  echoingTransport = do
    sentIdsRef <- newIORef []
    let transport =
          Transport
            { udpAttempt = \_ _ sentQuery isMatch -> do
                let sentId = word16At 0 sentQuery
                modifyIORef sentIdsRef (++ [sentId])
                let reply = makeReply sentId False q1
                pure (if isMatch reply then Just reply else Nothing)
            , tcpAttempt = \_ _ _ -> pure Nothing
            }
    pure (transport, sentIdsRef)


-- Property-based tests (master reference §12 Phase 2's round-trip
-- requirement and the OPT-echo/no-echo invariants).

-- | A lowercase-ASCII DNS label, 1-10 octets.
genLabel :: QC.Gen ByteString
genLabel = do
  n <- QC.choose (1, 10)
  cs <- QC.vectorOf n (QC.choose ('a', 'z'))
  pure (BS.pack (map (fromIntegral . fromEnum) cs))


genLabels :: QC.Gen [ByteString]
genLabels = do
  n <- QC.choose (1, 3)
  QC.vectorOf n genLabel


word16BEBytes :: Word16 -> ByteString
word16BEBytes w = BS.pack [fromIntegral (w `shiftR` 8), fromIntegral (w .&. 0xFF)]


{- | Build a syntactically valid query message: 12-byte header,
single question, and an optional EDNS(0) OPT (always version 0,
so every generated query gets either NXDOMAIN or NXDOMAIN+OPT,
never BADVERS — keeping the round-trip/echo properties simple).
-}
buildValidQuery :: Word16 -> Bool -> [ByteString] -> Word16 -> Word16 -> Maybe Word16 -> ByteString
buildValidQuery qid rd labels qtype qclass mPayloadSize =
  BS.concat
    ( [ word16BEBytes qid
      , BS.singleton (if rd then 0x01 else 0x00)
      , BS.singleton 0x00
      , word16BEBytes 1 -- QDCOUNT
      , word16BEBytes 0 -- ANCOUNT
      , word16BEBytes 0 -- NSCOUNT
      , word16BEBytes arcount
      , BS.concat (map labelBytes labels)
      , BS.singleton 0x00 -- root label
      , word16BEBytes qtype
      , word16BEBytes qclass
      ]
        <> optPart
    )
 where
  arcount = maybe 0 (const 1) mPayloadSize
  labelBytes l = BS.singleton (fromIntegral (BS.length l)) <> l
  optPart = case mPayloadSize of
    Nothing -> []
    Just payloadSize ->
      [ BS.singleton 0x00 -- OPT NAME: root
      , word16BEBytes 41 -- TYPE: OPT
      , word16BEBytes payloadSize -- CLASS: payload size
      , BS.singleton 0x00 -- TTL byte 1: EXTENDED-RCODE
      , BS.singleton 0x00 -- TTL byte 2: VERSION=0
      , word16BEBytes 0 -- TTL bytes 3-4: DO+Z
      , word16BEBytes 0 -- RDLENGTH
      ]


genValidQuery :: QC.Gen ByteString
genValidQuery = do
  qid <- QC.arbitrary
  rd <- QC.arbitrary
  labels <- genLabels
  qtype <- QC.elements [1, 2, 5, 15, 16, 28]
  hasOpt <- QC.arbitrary
  mPayloadSize <- if hasOpt then Just <$> QC.arbitrary else pure Nothing
  pure (buildValidQuery qid rd labels qtype 1 mPayloadSize)


-- | Force QDCOUNT (header bytes 4-5) to 2 in an otherwise-valid query.
setQdcount2 :: ByteString -> ByteString
setQdcount2 bs = BS.concat [BS.take 4 bs, BS.pack [0x00, 0x02], BS.drop 6 bs]


word16At :: Int -> ByteString -> Word16
word16At i bs = fromIntegral (BS.index bs i) * 256 + fromIntegral (BS.index bs (i + 1))


{- | A 'Forward' stub mimicking the pre-Milestone-4 placeholder
behavior (always SERVFAIL), used by the round-trip/echo properties
below: they assert invariants about response *shape* that hold
regardless of what a real forwarder returns, so a real
'DNS.Forwarder.forward' isn't needed here.
-}
placeholderForward :: ParsedQuery -> Maybe OptInfo -> ByteString -> IO ByteString
placeholderForward pq optInfo _ = pure (buildServFail pq optInfo)


propertyTests :: TestTree
propertyTests =
  testGroup
    "Properties (master reference §12 Phase 2)"
    [ QC.testProperty "every response round-trips through parseQuery" $
        QC.forAll genValidQuery $ \bs ->
          QC.ioProperty $ do
            mResp <- handleMessage testIsAllowed placeholderForward bs
            pure $ case mResp of
              Nothing -> True
              Just resp -> case parseQuery resp of
                Right _ -> True
                Left _ -> False
    , QC.testProperty "FORMERR for QDCOUNT>1 never echoes a question" $
        QC.forAll genValidQuery $ \bs ->
          QC.ioProperty $ do
            mResp <- handleMessage testIsAllowed placeholderForward (setQdcount2 bs)
            pure $ case mResp of
              Nothing -> True
              Just resp -> word16At 4 resp == 0
    , QC.testProperty "OPT is echoed iff the query carried one" $
        QC.forAll genValidQuery $ \bs ->
          QC.ioProperty $ do
            mResp <- handleMessage testIsAllowed placeholderForward bs
            pure $ case mResp of
              Nothing -> True
              Just resp -> (word16At 10 bs /= 0) == (word16At 10 resp /= 0)
    ]
