{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import DNS.Builder (buildBADVERS, buildFORMERR, buildNOTIMP, buildNXDomain, buildServFail)
import DNS.Parser
import DNS.Pipeline (handleMessage)
import DNS.Whitelist (isAllowed)
import Data.Bits (shiftR, (.&.))
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.Word (Word16, Word8)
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
    , propertyTests
    ]


whitelistTests :: TestTree
whitelistTests =
  testGroup
    "DNS.Whitelist"
    [ testGroup
        "exact match"
        [ testCase "example.com" $ isAllowed ["example", "com"] @?= True
        , testCase "google.com" $ isAllowed ["google", "com"] @?= True
        , testCase "haskell.org" $ isAllowed ["haskell", "org"] @?= True
        , testCase "case-folded EXAMPLE.COM" $ isAllowed ["EXAMPLE", "COM"] @?= True
        , testCase "notexample.com is not allowed" $ isAllowed ["notexample", "com"] @?= False
        ]
    , testGroup
        "suffix/subdomain match"
        [ testCase "www.example.com" $ isAllowed ["www", "example", "com"] @?= True
        , testCase "api.google.com" $ isAllowed ["api", "google", "com"] @?= True
        , testCase "www.haskell.org" $ isAllowed ["www", "haskell", "org"] @?= True
        , testCase "evil.notexample.com is not allowed" $
            isAllowed ["evil", "notexample", "com"] @?= False
        ]
    , QC.testProperty "any entry, extended with extra labels, is allowed" $
        QC.forAll ((,) <$> QC.elements entries <*> genLabels) $ \(entry, extra) ->
          isAllowed (extra <> entry)
    ]
 where
  entries = [["example", "com"], ["google", "com"], ["haskell", "org"]]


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


pipelineTests :: TestTree
pipelineTests =
  testGroup
    "DNS.Pipeline"
    [ -- example.com is whitelisted by this milestone, so Q1/Q1E now
      -- get the SERVFAIL placeholder instead of Milestones 1-2's NXDOMAIN.
      testCase "handleMessage Q1 == Just R1-ServFail (example.com is whitelisted)" $
        handleMessage q1 @?= Just r1ServFail
    , testCase "handleMessage Q1E == Just R1-ServFail with OPT" $
        handleMessage q1E @?= Just r1ServFailWithOpt
    , testCase "handleMessage Q2 (notexample.com, not whitelisted) == Just R2-NX" $
        handleMessage q2 @?= Just r2nx
    , testCase "handleMessage 11-byte garbage == Nothing" $
        handleMessage shortMessage @?= Nothing
    , testCase "handleMessage 12-byte header-only == FORMERR, no question" $
        handleMessage headerOnlyQDCount1 @?= Just formErrNoQuestion
    , testCase "handleMessage Q1 with reserved label type == FORMERR, no question" $
        handleMessage q1ReservedLabel @?= Just formErrNoQuestion
    , -- OPCODE gate runs before the whitelist check, so even though
      -- q1Opcode2's QNAME (example.com) is whitelisted, it still gets NOTIMP.
      testCase "handleMessage OPCODE=2 == NOTIMP (gate beats whitelist)" $
        handleMessage q1Opcode2 @?= Just notimpResponse
    , testCase "handleMessage QDCOUNT=2 == FORMERR, no question, no OPT" $
        handleMessage q1Qdcount2 @?= Just formErrNoQuestion
    , testCase "handleMessage QDCOUNT=2 with OPT == FORMERR with OPT echoed" $
        handleMessage q1EQdcount2 @?= Just formErrWithOpt
    , testCase "handleMessage double OPT == FORMERR, no question, no OPT" $
        handleMessage q1EDoubleOpt @?= Just formErrNoQuestion
    , testCase "handleMessage ANCOUNT=1 == FORMERR, no question, no OPT" $
        handleMessage q1Ancount1 @?= Just formErrNoQuestion
    , testCase "handleMessage EDNS VERSION=1 == BADVERS" $
        handleMessage q1EVersion1 @?= Just badversResponse
    ]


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


propertyTests :: TestTree
propertyTests =
  testGroup
    "Properties (master reference §12 Phase 2)"
    [ QC.testProperty "every response round-trips through parseQuery" $
        QC.forAll genValidQuery $ \bs ->
          case handleMessage bs of
            Nothing -> True
            Just resp -> case parseQuery resp of
              Right _ -> True
              Left _ -> False
    , QC.testProperty "FORMERR for QDCOUNT>1 never echoes a question" $
        QC.forAll genValidQuery $ \bs ->
          case handleMessage (setQdcount2 bs) of
            Nothing -> True
            Just resp -> word16At 4 resp == 0
    , QC.testProperty "OPT is echoed iff the query carried one" $
        QC.forAll genValidQuery $ \bs ->
          case handleMessage bs of
            Nothing -> True
            Just resp -> (word16At 10 bs /= 0) == (word16At 10 resp /= 0)
    ]
