// Loaded with `node --import` into a Relay that a test starts: its fetcher answers from fixtures and its name
// lookups never ask DNS, so the end-to-end tests make no network calls.
import dns from "node:dns";
import { network } from "../src/clips/fetch.js";
import { fixtureFetch, publicLookup, standardRoutes } from "./net.js";

network.fetch = fixtureFetch(standardRoutes()).fetch;
(dns.promises as any).lookup = async (host: string) => publicLookup(host);
