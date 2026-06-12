{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import DNS.Builder (buildNXDomain)
import DNS.Parser
import DNS.Pipeline (handleMessage)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Test.Tasty
import Test.Tasty.HUnit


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


main :: IO ()
main = defaultMain tests


tests :: TestTree
tests =
  testGroup
    "white-list-dns"
    [ parserTests
    , builderTests
    , pipelineTests
    ]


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
        , testCase "message shorter than 12 bytes -> Truncated" $
            parseQuery shortMessage @?= Left Truncated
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
        , testCase "12-byte header-only message, QDCOUNT=1 -> Truncated" $
            parseQuery headerOnlyQDCount1 @?= Left Truncated
        , testCase "reserved label type (0x47) -> ReservedLabelType" $
            parseQuery q1ReservedLabel @?= Left ReservedLabelType
        ]
    ]


builderTests :: TestTree
builderTests =
  testGroup
    "DNS.Builder"
    [ testCase "buildNXDomain Q1 == R1-NX" $
        case parseQuery q1 of
          Left err -> assertFailure ("Q1 should parse, got " <> show err)
          Right pq -> buildNXDomain pq @?= r1nx
    , testCase "R1-NX round-trips through parseQuery" $
        case parseQuery r1nx of
          Left err -> assertFailure ("R1-NX should parse, got " <> show err)
          Right _ -> pure ()
    ]


pipelineTests :: TestTree
pipelineTests =
  testGroup
    "DNS.Pipeline"
    [ testCase "handleMessage Q1 == Just R1-NX" $
        handleMessage q1 @?= Just r1nx
    , testCase "handleMessage 11-byte garbage == Nothing" $
        handleMessage shortMessage @?= Nothing
    , testCase "handleMessage Q1 with reserved label type == Nothing" $
        handleMessage q1ReservedLabel @?= Nothing
    ]
