import grpc
import uuid
import random
import time
from concurrent.futures import ThreadPoolExecutor, as_completed

# Import the generated classes
import facematch_pb2
import facematch_pb2_grpc

# --- Configuration ---
SERVER_ADDRESS = 'localhost:50051'
VECTOR_DIM = 512
NUM_PARALLEL_REQUESTS = 10
VECTORS_PER_REQUEST = 1

def generate_random_vector():
    """
    Generates a 512d vector using a normal distribution (mean 0, stddev 1),
    which matches the data created by the C++ ingestion_service.
    """
    return [random.normalvariate(0.0, 1.0) for _ in range(VECTOR_DIM)]

def send_single_batch_request(queries_to_send):
    """
    Connects to the server and sends one BatchRequest.
    """
    try:
        with grpc.insecure_channel(SERVER_ADDRESS) as channel:
            stub = facematch_pb2_grpc.FaceMatchStub(channel)
            request = facematch_pb2.BatchRequest(queries=queries_to_send)
            # Add a long timeout to handle server load
            response = stub.Search(request, timeout=3600)
            return response
    except grpc.RpcError as e:
        print(f"   [Thread] ❌ RPC failed: {e.code()} - {e.details()}")
        return None

def run_parallel_test():
    """
    Runs a multi-stage test to verify concurrency and data persistence.
    """
    print("--- Test Phase 1: Seeding the database ---")
    
    probe_id = f"probe-vector-{uuid.uuid4()}"
    probe_vector = generate_random_vector()
    
    print(f"Sending initial probe vector with ID: {probe_id}")
    initial_query = [facematch_pb2.Query(id=probe_id, vector=probe_vector, platform_id="parallel_platform")]
    
    response = send_single_batch_request(initial_query)
    if not response:
        print("❌ CRITICAL: Failed to send initial probe vector. Aborting test.")
        return
    print("✅ Probe vector sent successfully. It is now in the server's write queue.\n")
    
    # --- THIS IS THE CRITICAL FIX ---
    # Wait for 6 seconds to GUARANTEE the server's 5-second writer thread has run.
    print("Waiting 6 seconds for the background writer to update the database...")
    time.sleep(6)

    print(f"\n--- Test Phase 2: Launching {NUM_PARALLEL_REQUESTS} concurrent requests ---")
    
    tasks = []
    with ThreadPoolExecutor(max_workers=NUM_PARALLEL_REQUESTS) as executor:
        for i in range(NUM_PARALLEL_REQUESTS):
            current_batch = [
                facematch_pb2.Query(id=str(uuid.uuid4()), vector=generate_random_vector(), platform_id="parallel_platform")
                for _ in range(VECTORS_PER_REQUEST)
            ]
            
            if i == 4:
                print(f"[Main] Injecting probe vector into request #{i+1}...")
                current_batch.append(facematch_pb2.Query(id=probe_id, vector=probe_vector, platform_id="parallel_platform"))

            tasks.append(executor.submit(send_single_batch_request, current_batch))

        probe_test_passed = False
        for future in as_completed(tasks):
            res = future.result()
            if res:
                for result in res.results:
                    if result.id == probe_id:
                        print(f"✅ [Main] Received result for probe vector!")
                        if result.thresold_passed:
                            probe_test_passed = True
                            print("   -> Result: Threshold Passed (Correct, as it matched itself)")
                        else:
                            print("   -> Result: Threshold FAILED (Incorrect!)")

    print("\n--- Test Phase 3: Final Results ---")
    if probe_test_passed:
        print("✅ PASSED: The probe vector was successfully stored and then found in a parallel search.")
    else:
        print("❌ FAILED: The probe vector was not found or its threshold check failed.")


if __name__ == '__main__':
    run_parallel_test()