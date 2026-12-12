import { serveSupportFunction } from "../_shared/support_runtime.ts";
import { serveSupportUnavailable, supportSchemaReady } from "../_shared/support_unavailable.ts";

if (supportSchemaReady()) serveSupportFunction("retention-cleanup");
else serveSupportUnavailable();
