module Main (main) where

import Control.Concurrent (forkIO)
import Control.Monad (void)
import DNS.Forwarder (newIdCounter, productionTransport)
import DNS.Forwarder qualified as Forwarder
import DNS.Listener.TCP (runTCP)
import DNS.Listener.UDP (runUDP)
import DNS.Pipeline (handleMessage)
import Network.Socket (PortNumber)


-- | Hard-coded for Milestone 1; configurability arrives in Milestone 6.
port :: PortNumber
port = 15353


main :: IO ()
main = do
  putStrLn $ "White-list DNS server, listening on port (TCP/UDP):" <> show port
  idCounter <- newIdCounter
  let handler = handleMessage (Forwarder.forward idCounter productionTransport)
  void (forkIO (runUDP port handler))
  runTCP port handler
