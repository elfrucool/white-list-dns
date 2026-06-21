{- | Configuration loading: a mandatory @key = value@ config file plus CLI
flag overrides (master reference §10 phase 8, §12 Phase 8), merged into a
validated 'Config' used once at startup to wire up every other module.
Every value here is read once; there is no reload (see
@ai-context/sessions/2026-06-19-00-milestone-5-plan.md@ decision #2).
-}
module DNS.Config
  ( Config (..)
  , ConfigError (..)
  , renderConfigError
  , CliArgs (..)
  , cliParserInfo
  , loadConfig
  )
where

import Control.Exception (IOException, try)
import Data.Bifunctor (first)
import Data.Char (isSpace)
import Data.List (dropWhileEnd, elemIndices)
import Data.Maybe (fromMaybe)
import Network.Socket (HostName, PortNumber)
import Options.Applicative


-- | The fully resolved, validated configuration used for the process's lifetime.
data Config = Config
  { configPort :: PortNumber
  , configWhitelistPath :: FilePath
  , configUpstreams :: [(HostName, PortNumber)]
  , configTimeoutSeconds :: Int
  , configRetries :: Int
  }
  deriving (Show, Eq)


{- | Every config value, individually optional — the shape both the
config-file parser and the CLI parser produce, before merging
(CLI-overrides-file, per decision #4) and validating into a 'Config'.
A repeated 'port'/'whitelist'/'timeout-seconds'/'retries' key (in the
file) keeps only its last occurrence; 'upstream' instead accumulates,
in file order (first line is primary, per decision #6).
-}
data ConfigValues = ConfigValues
  { cvPort :: Maybe PortNumber
  , cvWhitelistPath :: Maybe FilePath
  , cvUpstreams :: Maybe [(HostName, PortNumber)]
  , cvTimeoutSeconds :: Maybe Int
  , cvRetries :: Maybe Int
  }


emptyConfigValues :: ConfigValues
emptyConfigValues = ConfigValues Nothing Nothing Nothing Nothing Nothing


-- | Why configuration failed to load (master reference §8.5 load-or-refuse, by analogy).
data ConfigError
  = ConfigFileUnreadable FilePath
  | ConfigFileInvalidLine FilePath Int String
  | ConfigMissingKey String
  deriving (Show, Eq)


renderConfigError :: ConfigError -> String
renderConfigError (ConfigFileUnreadable path) = "cannot read config file: " <> path
renderConfigError (ConfigFileInvalidLine path lineNo msg) =
  path <> ":" <> show lineNo <> ": " <> msg
renderConfigError (ConfigMissingKey key) =
  "missing required config value (set it in the config file or pass the corresponding flag): "
    <> key


-- | The result of parsing the command line: the mandatory config-file path, plus overrides.
data CliArgs = CliArgs
  { cliConfigPath :: FilePath
  , cliOverrides :: ConfigValues
  }


-- | Load and validate configuration: read+parse the config file, merge CLI overrides, validate.
loadConfig :: CliArgs -> IO (Either ConfigError Config)
loadConfig (CliArgs path overrides) = do
  result <- try (readFile path) :: IO (Either IOException String)
  pure $ case result of
    Left _ -> Left (ConfigFileUnreadable path)
    Right contents -> do
      fileValues <- parseConfigFile path contents
      validate (mergeOverrides fileValues overrides)


-- | CLI values win over the config file's values, field by field.
mergeOverrides :: ConfigValues -> ConfigValues -> ConfigValues
mergeOverrides base override =
  ConfigValues
    { cvPort = cvPort override `orElse` cvPort base
    , cvWhitelistPath = cvWhitelistPath override `orElse` cvWhitelistPath base
    , cvUpstreams = cvUpstreams override `orElse` cvUpstreams base
    , cvTimeoutSeconds = cvTimeoutSeconds override `orElse` cvTimeoutSeconds base
    , cvRetries = cvRetries override `orElse` cvRetries base
    }
 where
  orElse (Just x) _ = Just x
  orElse Nothing y = y


-- | Every field must be present after merging; the upstream list must be non-empty.
validate :: ConfigValues -> Either ConfigError Config
validate cv =
  Config
    <$> require "port" (cvPort cv)
    <*> require "whitelist" (cvWhitelistPath cv)
    <*> (require "upstream" (cvUpstreams cv) >>= requireNonEmpty "upstream")
    <*> require "timeout-seconds" (cvTimeoutSeconds cv)
    <*> require "retries" (cvRetries cv)
 where
  require key = maybe (Left (ConfigMissingKey key)) Right
  requireNonEmpty key xs
    | null xs = Left (ConfigMissingKey key)
    | otherwise = Right xs


-- Config-file parsing (decision #6/#14: `key = value`, `#` comments, blank lines ignored).

{- | Parse the @key = value@ config file into individually-optional
'ConfigValues', failing loudly on any unrecognized key or malformed
value and naming the file and line number (mirrors
'DNS.Whitelist.parseWhitelist's posture).
-}
parseConfigFile :: FilePath -> String -> Either ConfigError ConfigValues
parseConfigFile path contents = foldlEither step emptyConfigValues numberedLines
 where
  numberedLines = zip [1 :: Int ..] (map stripCR (lines contents))

  step cv (lineNo, rawLine) = case parseKeyValueLine rawLine of
    Left err -> Left (ConfigFileInvalidLine path lineNo err)
    Right Nothing -> Right cv
    Right (Just (key, value)) ->
      first (ConfigFileInvalidLine path lineNo) (applyKey key value cv)


foldlEither :: (b -> a -> Either e b) -> b -> [a] -> Either e b
foldlEither _ acc [] = Right acc
foldlEither f acc (x : xs) = f acc x >>= \acc' -> foldlEither f acc' xs


stripCR :: String -> String
stripCR s
  | not (null s) && last s == '\r' = init s
  | otherwise = s


trim :: String -> String
trim = dropWhileEnd isSpace . dropWhile isSpace


-- | A blank/comment line parses to 'Nothing'; otherwise split on the first @=@.
parseKeyValueLine :: String -> Either String (Maybe (String, String))
parseKeyValueLine line
  | null trimmed = Right Nothing
  | take 1 trimmed == "#" = Right Nothing
  | otherwise = case break (== '=') trimmed of
      (_, "") -> Left "expected 'key = value'"
      (key, '=' : rawValue) -> Right (Just (trim key, trim rawValue))
      _ -> Left "expected 'key = value'"
 where
  trimmed = trim line


applyKey :: String -> String -> ConfigValues -> Either String ConfigValues
applyKey "port" rawValue cv = (\p -> cv {cvPort = Just p}) <$> parsePort rawValue
applyKey "whitelist" rawValue cv = Right cv {cvWhitelistPath = Just rawValue}
applyKey "timeout-seconds" rawValue cv =
  (\t -> cv {cvTimeoutSeconds = Just t}) <$> parsePositiveInt rawValue
applyKey "retries" rawValue cv =
  (\r -> cv {cvRetries = Just r}) <$> parseNonNegativeInt rawValue
applyKey "upstream" rawValue cv =
  (\u -> cv {cvUpstreams = Just (fromMaybe [] (cvUpstreams cv) <> [u])}) <$> parseUpstream rawValue
applyKey key _ _ = Left ("unknown config key: " <> key)


-- CLI parsing (optparse-applicative).

cliParserInfo :: ParserInfo CliArgs
cliParserInfo =
  info
    (helper <*> cliParser)
    ( fullDesc
        <> progDesc "A whitelist-filtering DNS proxy"
        <> header "white-list-dns"
    )


cliParser :: Parser CliArgs
cliParser =
  CliArgs
    <$> strOption
      ( long "config"
          <> metavar "PATH"
          <> help "Path to the key = value config file (required)"
      )
    <*> cliOverridesParser


cliOverridesParser :: Parser ConfigValues
cliOverridesParser =
  ConfigValues
    <$> optional
      ( option
          (eitherReader parsePort)
          (long "port" <> metavar "PORT" <> help "Listening port (default in sample config: 53)")
      )
    <*> optional
      ( strOption
          (long "whitelist" <> metavar "PATH" <> help "Path to the whitelist file")
      )
    <*> upstreamsOverride
    <*> optional
      ( option
          (eitherReader parsePositiveInt)
          (long "timeout-seconds" <> metavar "N" <> help "Per-upstream-attempt timeout, in seconds")
      )
    <*> optional
      ( option
          (eitherReader parseNonNegativeInt)
          (long "retries" <> metavar "N" <> help "How many additional attempts after the first")
      )


{- | If given at all on the CLI, @--upstream@ replaces the config file's
entire upstream list rather than merging with it (one flag per
upstream, in priority order; first wins as primary).
-}
upstreamsOverride :: Parser (Maybe [(HostName, PortNumber)])
upstreamsOverride = toMaybeList <$> many upstreamOption
 where
  toMaybeList [] = Nothing
  toMaybeList xs = Just xs
  upstreamOption =
    option
      (eitherReader parseUpstream)
      ( long "upstream"
          <> metavar "HOST:PORT"
          <> help
            "An upstream resolver, host:port (or [ipv6]:port); repeatable. \
            \Replaces, not merges with, the config file's upstream list."
      )


-- Value parsers shared between the config-file and CLI paths.

parsePort :: String -> Either String PortNumber
parsePort s = case reads s of
  [(n, "")] | n >= (1 :: Int) && n <= 65535 -> Right (fromIntegral n)
  _ -> Left ("invalid port (expected 1-65535): " <> show s)


parsePositiveInt :: String -> Either String Int
parsePositiveInt s = case reads s of
  [(n, "")] | n > (0 :: Int) -> Right n
  _ -> Left ("expected a positive integer, got " <> show s)


parseNonNegativeInt :: String -> Either String Int
parseNonNegativeInt s = case reads s of
  [(n, "")] | n >= (0 :: Int) -> Right n
  _ -> Left ("expected a non-negative integer, got " <> show s)


{- | Parse an @upstream@ value as either a bracketed IPv6 literal plus port
(@[host]:port@) or a plain IPv4/hostname plus port (@host:port@, split on
the rightmost @:@, unambiguous since neither an IPv4 dotted-quad nor a
DNS hostname contains a colon).
-}
parseUpstream :: String -> Either String (HostName, PortNumber)
parseUpstream s@('[' : rest) = case break (== ']') rest of
  (_, "") -> Left ("unclosed '[' in upstream literal: " <> show s)
  (host, ']' : ':' : portStr) | not (null portStr) -> (,) host <$> parsePort portStr
  (_, _) -> Left ("expected \"]:port\" after the bracketed host in: " <> show s)
parseUpstream s = case splitAtLastColon s of
  Nothing -> Left ("upstream must be \"host:port\" or \"[host]:port\", got: " <> show s)
  Just ("", _) -> Left ("upstream is missing a host: " <> show s)
  Just (host, portStr) -> (,) host <$> parsePort portStr


splitAtLastColon :: String -> Maybe (String, String)
splitAtLastColon s = case elemIndices ':' s of
  [] -> Nothing
  idxs -> let i = last idxs in Just (take i s, drop (i + 1) s)
