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
# --- THIS IS THE FIX ---
# Change the seed to a different number (e.g., 99) to avoid collision with the ingestion service's data.
DETERMINISTIC_SEED = 312
# --- END OF FIX ---

# --- Test Functions ---

def send_single_batch_request(queries_to_send, timeout=60):
    """Helper function to send one gRPC request."""
    try:
        with grpc.insecure_channel(SERVER_ADDRESS) as channel:
            stub = facematch_pb2_grpc.FaceMatchStub(channel)
            # The proto message is BatchRequest, not a grpc object
            request = facematch_pb2.BatchRequest(queries=queries_to_send)
            return stub.Search(request, timeout=timeout)
    except grpc.RpcError as e:
        print(f"   [Thread] ❌ RPC failed: {e.code()} - {e.details()}")
        return None

def generate_deterministic_vector():
    """Generates the same vector every time."""
    random.seed(DETERMINISTIC_SEED)
    # Use a normal distribution for more realistic data
    return [random.normalvariate(0.0, 1.0) for _ in range(VECTOR_DIM)]

def generate_random_vector():
    """Generates a new random vector every time."""
    return [random.normalvariate(0.0, 1.0) for _ in range(VECTOR_DIM)]

# --- Test Cases ---

def test_1_basic_persistence():
    """
    Tests the most fundamental feature: can the server store a vector and then find it?
    """
    print("--- Test 1: Basic Persistence (Slow & Deliberate) ---")
    vector = generate_deterministic_vector()
    
    # First Run: Send the vector. The result should be 'No'.
    print("Step 1: Sending a new deterministic vector...")
    id_1 = f"deterministic-{uuid.uuid4()}"
    query_1 = [facematch_pb2.Query(id=id_1, vector=vector, platform_id="test_platform_1")]
    response_1 = send_single_batch_request(query_1)
    
    if not response_1 or not response_1.results:
        print(f"❌ FAILED: Server did not return a result on the first run.")
        return False
    
    if response_1.results[0].thresold_passed:
        print(f"❌ FAILED: First run should not have found a match, but it did.")
        return False
    print("✅ Correct: First run did not find a match.")

    # Wait a moment for the synchronous write to complete.
    time.sleep(1)

    # Second Run: Send the exact same vector. The result MUST be 'Yes'.
    print("Step 2: Sending the same vector again...")
    id_2 = f"deterministic-{uuid.uuid4()}"
    query_2 = [facematch_pb2.Query(id=id_2, vector=vector, platform_id="test_platform_2")]
    response_2 = send_single_batch_request(query_2)

    if response_2 and response_2.results and response_2.results[0].thresold_passed:
        print("✅ Correct: Second run found the self-match.")
        print("✅ PASSED: Basic persistence test.\n")
        return True
    else:
        print(f"❌ FAILED: Second run did not find the vector it just stored.")
        return False

def test_2_parallel_load():
    """
    Tests if the server can handle a burst of concurrent requests without crashing.
    """
    print("--- Test 2: Parallel Load Test ---")
    print("Launching 10 concurrent requests with random data...")
    tasks = []
    success_count = 0
    with ThreadPoolExecutor(max_workers=10) as executor:
        for i in range(10):
            batch = [facematch_pb2.Query(id=str(uuid.uuid4()), vector=generate_random_vector(), platform_id="batch_test_platform") for _ in range(2)]
            tasks.append(executor.submit(send_single_batch_request, batch))
        
        for future in as_completed(tasks):
            if future.result() is not None:
                success_count += 1
    
    if success_count == 10:
        print("✅ PASSED: Server handled all 10 concurrent requests without crashing.\n")
        return True
    else:
        print(f"❌ FAILED: Server only handled {success_count}/10 requests.\n")
        return False

# --- Main Execution ---

if __name__ == '__main__':
    print("====== Starting Comprehensive Server Test Suite ======\n")
    
    # It's good practice to start with a clean state for a master test
    print("NOTE: For a reliable test, please restart the server and clear artifacts before running.")
    
    test_1_ok = test_1_basic_persistence()
    test_2_ok = False
    if test_1_ok:
        test_2_ok = test_2_parallel_load()

    print("--- Final Summary ---")
    print(f"Basic Persistence Test: {'✅ PASSED' if test_1_ok else '❌ FAILED'}")
    print(f"Parallel Load Test:     {'✅ PASSED' if test_2_ok else '❌ FAILED'}")

    if test_1_ok and test_2_ok:
        print("\n🎉 All tests passed. The server is working correctly.")
    else:
        print("\n🔥 One or more tests failed.")