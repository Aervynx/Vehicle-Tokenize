import { ethers } from "ethers";

export interface PeriodReportPayload {
  periodId: string;
  assetId: string;
  grossRevenue: bigint;
  opex: bigint;
  reserve: bigint;
  fleetHealthIndex: bigint;
  telemetryRoot: string;
  deadline: bigint;
  nonce: bigint;
}

const REPORT_TYPES = {
  PeriodReport: [
    { name: "periodId", type: "bytes32" },
    { name: "assetId", type: "bytes32" },
    { name: "grossRevenue", type: "uint256" },
    { name: "opex", type: "uint256" },
    { name: "reserve", type: "uint256" },
    { name: "fleetHealthIndex", type: "uint256" },
    { name: "telemetryRoot", type: "bytes32" },
    { name: "deadline", type: "uint256" },
    { name: "nonce", type: "uint256" },
  ],
};

/**
 * Generates an EIP-712 signature matching VehicleReportVerifier.sol domain and struct hash.
 */
export async function signPeriodReport(
  privateKey: string,
  chainId: number,
  verifierAddress: string,
  report: PeriodReportPayload
): Promise<{ signer: string; signature: string }> {
  const wallet = new ethers.Wallet(privateKey);

  const domain = {
    name: "AervynxVehicleReportVerifier",
    version: "1",
    chainId,
    verifyingContract: verifierAddress,
  };

  const signature = await wallet.signTypedData(domain, REPORT_TYPES, report);
  return { signer: wallet.address, signature };
}

// Example CLI execution for DotOne Chain (ID: 505)
async function main() {
  const verifierAddress = process.env.VERIFIER_PROXY;
  const oracle1Key = process.env.ORACLE_1_PRIVATE_KEY;
  const oracle2Key = process.env.ORACLE_2_PRIVATE_KEY;
  const chainId = Number(process.env.CHAIN_ID ?? 505);

  if (!verifierAddress || !oracle1Key || !oracle2Key) {
    throw new Error("Set VERIFIER_PROXY, ORACLE_1_PRIVATE_KEY, and ORACLE_2_PRIVATE_KEY in .env");
  }

  const USDT = 1_000_000n;
  const report: PeriodReportPayload = {
    periodId: ethers.id("PERIOD_2026_01"),
    assetId: ethers.id("VAN_FLEET_01"),
    grossRevenue: 100_000n * USDT,
    opex: 10_000n * USDT,
    reserve: 15_000n * USDT,
    fleetHealthIndex: 75n,
    telemetryRoot: ethers.id("TELEMETRY_MERKLE_ROOT_01"),
    deadline: BigInt(Math.floor(Date.now() / 1000) + 3600),
    nonce: 0n,
  };

  const sig1 = await signPeriodReport(oracle1Key, chainId, verifierAddress, report);
  const sig2 = await signPeriodReport(oracle2Key, chainId, verifierAddress, report);

  console.log("Oracle 1:", sig1.signer);
  console.log("Oracle 2:", sig2.signer);
  console.log("Calldata signatures array:", JSON.stringify([sig1.signature, sig2.signature], null, 2));
}

if (require.main === module) {
  main().catch((err) => {
    console.error(err);
    process.exit(1);
  });
}
