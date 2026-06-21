module Main (main) where

import Control.Concurrent (forkIO)
import Control.Monad (void)
import DNS.Config (Config (..), cliParserInfo, loadConfig, renderConfigError)
import DNS.Forwarder (ForwarderConfig (..), newIdCounter, productionTransport)
import DNS.Forwarder qualified as Forwarder
import DNS.Listener.TCP (runTCP)
import DNS.Listener.UDP (runUDP)
import DNS.Pipeline (handleMessage)
import DNS.Whitelist (isAllowed, loadWhitelistFile, renderWhitelistError)
import Options.Applicative (execParser)
import System.Exit (die)


main :: IO ()
main = do
  cliArgs <- execParser cliParserInfo
  config <- either (die . renderConfigError) pure =<< loadConfig cliArgs
  matcher <- either (die . renderWhitelistError) pure =<< loadWhitelistFile (configWhitelistPath config)

  putStrLn $ "White-list DNS server, listening on port (TCP/UDP): " <> show (configPort config)

  idCounter <- newIdCounter
  let forwarderConfig =
        ForwarderConfig
          { forwarderUpstreams = configUpstreams config
          , forwarderTimeoutMicros = configTimeoutSeconds config * 1_000_000
          , forwarderRetries = configRetries config
          }
      transport = productionTransport (forwarderTimeoutMicros forwarderConfig)
      handler =
        handleMessage
          (isAllowed matcher)
          (Forwarder.forward idCounter transport forwarderConfig)
  void (forkIO (runUDP (configPort config) handler))
  runTCP (configPort config) handler
