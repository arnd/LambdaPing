"""
AWS Lambda function for network latency measurement and connectivity testing.
Implements UDP-based peer-to-peer communication with firewall hole punching.
"""

import json
import socket
import time
import os
import logging
import uuid
from datetime import datetime, timedelta
from typing import Dict, List, Optional, Tuple
import boto3
from botocore.exceptions import ClientError

# Configure logging
logger = logging.getLogger()
logger.setLevel(logging.INFO)

# Initialize AWS clients
dynamodb = boto3.resource('dynamodb')
ec2_client = boto3.client('ec2')

# Environment variables
TABLE_NAME = os.environ.get('DYNAMODB_TABLE_NAME', 'LambdaPingRegistry')
UDP_PORT_BASE = int(os.environ.get('UDP_PORT_BASE', '9000'))
TIMEOUT_SECONDS = int(os.environ.get('TIMEOUT_SECONDS', '5'))
PING_COUNT = int(os.environ.get('PING_COUNT', '3'))
REGISTRATION_TTL_MINUTES = int(os.environ.get('REGISTRATION_TTL_MINUTES', '10'))


class InstanceInfo:
    """Container for Lambda instance information"""
    
    def __init__(self, instance_id: str, vpc_id: str, subnet_id: str, 
                 private_ip: str, timestamp: str, udp_port: int = UDP_PORT_BASE):
        self.instance_id = instance_id
        self.vpc_id = vpc_id
        self.subnet_id = subnet_id
        self.private_ip = private_ip
        self.timestamp = timestamp
        self.udp_port = udp_port
    
    def to_dict(self) -> Dict:
        """Convert to dictionary for DynamoDB storage"""
        return {
            'instance_id': self.instance_id,
            'vpc_id': self.vpc_id,
            'subnet_id': self.subnet_id,
            'private_ip': self.private_ip,
            'timestamp': self.timestamp,
            'udp_port': self.udp_port,
            'ttl': int((datetime.utcnow() + timedelta(minutes=REGISTRATION_TTL_MINUTES)).timestamp())
        }
    
    @classmethod
    def from_dict(cls, data: Dict) -> 'InstanceInfo':
        """Create instance from DynamoDB item"""
        return cls(
            instance_id=data['instance_id'],
            vpc_id=data['vpc_id'],
            subnet_id=data['subnet_id'],
            private_ip=data['private_ip'],
            timestamp=data['timestamp'],
            udp_port=data.get('udp_port', UDP_PORT_BASE)
        )


class LatencyMeasurement:
    """Container for latency measurement results"""
    
    def __init__(self, source_instance_id: str, target_instance_id: str,
                 target_ip: str, success: bool, rtt_ms: Optional[float] = None,
                 error: Optional[str] = None):
        self.source_instance_id = source_instance_id
        self.target_instance_id = target_instance_id
        self.target_ip = target_ip
        self.success = success
        self.rtt_ms = rtt_ms
        self.error = error
        self.timestamp = datetime.utcnow().isoformat()
    
    def to_json(self) -> str:
        """Convert to JSON for CloudWatch logging"""
        return json.dumps({
            'measurement_type': 'network_latency',
            'timestamp': self.timestamp,
            'source_instance_id': self.source_instance_id,
            'target_instance_id': self.target_instance_id,
            'target_ip': self.target_ip,
            'success': self.success,
            'rtt_ms': self.rtt_ms,
            'error': self.error
        })


def get_instance_metadata() -> Tuple[str, str]:
    """
    Retrieve VPC ID and Subnet ID from Lambda execution environment.
    In VPC-enabled Lambda, these are available via ENI metadata.
    """
    try:
        # Get network interfaces attached to this Lambda execution
        response = ec2_client.describe_network_interfaces(
            Filters=[
                {'Name': 'status', 'Values': ['in-use']},
                {'Name': 'description', 'Values': ['*Lambda*']}
            ]
        )
        
        if response['NetworkInterfaces']:
            # Use the first interface found
            eni = response['NetworkInterfaces'][0]
            vpc_id = eni.get('VpcId', 'unknown')
            subnet_id = eni.get('SubnetId', 'unknown')
            return vpc_id, subnet_id
    except Exception as e:
        logger.warning(f"Failed to retrieve metadata from ENI: {e}")
    
    # Fallback to environment variables if available
    vpc_id = os.environ.get('VPC_ID', 'unknown')
    subnet_id = os.environ.get('SUBNET_ID', 'unknown')
    return vpc_id, subnet_id


def get_private_ip() -> str:
    """Get the private IP address of this Lambda instance"""
    try:
        # Try to get local IP by creating a socket connection
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.settimeout(0)
        try:
            # Connect to a public DNS server (doesn't actually send data)
            s.connect(('8.8.8.8', 80))
            private_ip = s.getsockname()[0]
        finally:
            s.close()
        return private_ip
    except Exception as e:
        logger.warning(f"Failed to retrieve private IP: {e}")
        return '0.0.0.0'


def register_instance(table, instance_info: InstanceInfo) -> bool:
    """Register this Lambda instance in DynamoDB"""
    try:
        table.put_item(Item=instance_info.to_dict())
        logger.info(f"Successfully registered instance: {instance_info.instance_id}")
        return True
    except ClientError as e:
        logger.error(f"Failed to register instance: {e}")
        return False


def discover_peers(table, current_instance_id: str) -> List[InstanceInfo]:
    """Query DynamoDB to discover peer instances"""
    peers = []
    try:
        # Scan table for all registered instances (excluding self)
        response = table.scan()
        
        current_time = int(datetime.utcnow().timestamp())
        
        for item in response.get('Items', []):
            # Skip self and expired entries
            if item['instance_id'] == current_instance_id:
                continue
            
            # Check if TTL hasn't expired
            if item.get('ttl', 0) > current_time:
                peers.append(InstanceInfo.from_dict(item))
        
        logger.info(f"Discovered {len(peers)} peer instances")
        return peers
        
    except ClientError as e:
        logger.error(f"Failed to discover peers: {e}")
        return []


def create_udp_socket(port: int) -> Optional[socket.socket]:
    """Create and bind a UDP socket for communication"""
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.bind(('0.0.0.0', port))
        sock.settimeout(TIMEOUT_SECONDS)
        logger.info(f"UDP socket created and bound to port {port}")
        return sock
    except Exception as e:
        logger.error(f"Failed to create UDP socket: {e}")
        return None


def udp_hole_punch(sock: socket.socket, target_ip: str, target_port: int) -> bool:
    """
    Perform UDP hole punching to establish communication path.
    Sends initial packets to 'punch' through NAT/firewall.
    """
    try:
        # Send multiple punch packets to ensure NAT entry is created
        punch_message = b'PUNCH'
        for i in range(3):
            sock.sendto(punch_message, (target_ip, target_port))
            time.sleep(0.1)
        
        logger.info(f"UDP hole punch sent to {target_ip}:{target_port}")
        return True
    except Exception as e:
        logger.error(f"UDP hole punch failed: {e}")
        return False


def measure_udp_latency(sock: socket.socket, target_ip: str, 
                       target_port: int, ping_count: int = PING_COUNT) -> Optional[float]:
    """
    Measure UDP latency by sending ping packets and measuring round-trip time.
    Returns average RTT in milliseconds, or None if all attempts fail.
    """
    rtts = []
    
    for seq in range(ping_count):
        try:
            # Create ping message with sequence number and timestamp
            ping_data = {
                'type': 'PING',
                'seq': seq,
                'timestamp': time.time()
            }
            message = json.dumps(ping_data).encode('utf-8')
            
            # Send ping
            send_time = time.time()
            sock.sendto(message, (target_ip, target_port))
            
            # Wait for response (with timeout)
            try:
                data, addr = sock.recvfrom(1024)
                recv_time = time.time()
                
                # Parse response
                response = json.loads(data.decode('utf-8'))
                
                # Verify this is a PONG response
                if response.get('type') == 'PONG' and response.get('seq') == seq:
                    # Calculate RTT accounting for clock skew
                    # Use send/receive times on our side for accuracy
                    rtt_ms = (recv_time - send_time) * 1000
                    rtts.append(rtt_ms)
                    logger.debug(f"Ping {seq}: RTT = {rtt_ms:.2f} ms")
                
            except socket.timeout:
                logger.warning(f"Ping {seq} to {target_ip} timed out")
                continue
            
            # Small delay between pings
            time.sleep(0.1)
            
        except Exception as e:
            logger.error(f"Error during ping {seq}: {e}")
            continue
    
    if rtts:
        avg_rtt = sum(rtts) / len(rtts)
        logger.info(f"Average RTT to {target_ip}: {avg_rtt:.2f} ms ({len(rtts)}/{ping_count} successful)")
        return avg_rtt
    
    return None


def handle_udp_responses(sock: socket.socket, duration_seconds: int = 2):
    """
    Listen for incoming UDP packets and respond to pings.
    This enables bidirectional communication.
    """
    sock.settimeout(0.1)  # Short timeout for non-blocking behavior
    start_time = time.time()
    
    while time.time() - start_time < duration_seconds:
        try:
            data, addr = sock.recvfrom(1024)
            
            # Parse incoming message
            try:
                message = json.loads(data.decode('utf-8'))
                
                if message.get('type') == 'PING':
                    # Respond with PONG
                    pong_data = {
                        'type': 'PONG',
                        'seq': message.get('seq'),
                        'timestamp': time.time()
                    }
                    response = json.dumps(pong_data).encode('utf-8')
                    sock.sendto(response, addr)
                    logger.debug(f"Responded to ping from {addr}")
                    
            except (json.JSONDecodeError, UnicodeDecodeError):
                # Ignore malformed messages
                pass
                
        except socket.timeout:
            continue
        except Exception as e:
            logger.error(f"Error handling UDP response: {e}")


def test_peer_connectivity(sock: socket.socket, peer: InstanceInfo, 
                          current_instance_id: str) -> LatencyMeasurement:
    """
    Test connectivity and measure latency to a peer instance.
    Implements UDP hole punching followed by latency measurement.
    """
    logger.info(f"Testing connectivity to peer {peer.instance_id} at {peer.private_ip}")
    
    # Step 1: Perform UDP hole punching
    if not udp_hole_punch(sock, peer.private_ip, peer.udp_port):
        return LatencyMeasurement(
            source_instance_id=current_instance_id,
            target_instance_id=peer.instance_id,
            target_ip=peer.private_ip,
            success=False,
            error="UDP hole punching failed"
        )
    
    # Step 2: Brief listening period to allow peer to punch back
    handle_udp_responses(sock, duration_seconds=1)
    
    # Step 3: Measure latency
    avg_rtt = measure_udp_latency(sock, peer.private_ip, peer.udp_port)
    
    if avg_rtt is not None:
        return LatencyMeasurement(
            source_instance_id=current_instance_id,
            target_instance_id=peer.instance_id,
            target_ip=peer.private_ip,
            success=True,
            rtt_ms=round(avg_rtt, 2)
        )
    else:
        return LatencyMeasurement(
            source_instance_id=current_instance_id,
            target_instance_id=peer.instance_id,
            target_ip=peer.private_ip,
            success=False,
            error="No response received"
        )


def lambda_handler(event, context):
    """
    Main Lambda handler function.
    
    Workflow:
    1. Register this Lambda instance in DynamoDB
    2. Discover peer instances
    3. Test connectivity and measure latency to each peer
    4. Log results to CloudWatch
    """
    logger.info(f"Lambda function invoked. Request ID: {context.request_id}")
    
    # Generate unique instance ID for this invocation
    instance_id = str(uuid.uuid4())
    
    # Get instance metadata
    vpc_id, subnet_id = get_instance_metadata()
    private_ip = get_private_ip()
    
    logger.info(f"Instance metadata - VPC: {vpc_id}, Subnet: {subnet_id}, IP: {private_ip}")
    
    # Create instance info
    instance_info = InstanceInfo(
        instance_id=instance_id,
        vpc_id=vpc_id,
        subnet_id=subnet_id,
        private_ip=private_ip,
        timestamp=datetime.utcnow().isoformat()
    )
    
    # Get DynamoDB table
    table = dynamodb.Table(TABLE_NAME)
    
    # Register this instance
    if not register_instance(table, instance_info):
        return {
            'statusCode': 500,
            'body': json.dumps({'error': 'Failed to register instance'})
        }
    
    # Discover peer instances
    peers = discover_peers(table, instance_id)
    
    if not peers:
        logger.info("No peer instances found")
        return {
            'statusCode': 200,
            'body': json.dumps({
                'message': 'No peers to test',
                'instance_id': instance_id,
                'vpc_id': vpc_id,
                'subnet_id': subnet_id
            })
        }
    
    # Create UDP socket
    sock = create_udp_socket(UDP_PORT_BASE)
    if not sock:
        return {
            'statusCode': 500,
            'body': json.dumps({'error': 'Failed to create UDP socket'})
        }
    
    try:
        measurements = []
        
        # Test connectivity to each peer
        for peer in peers:
            measurement = test_peer_connectivity(sock, peer, instance_id)
            measurements.append(measurement)
            
            # Log to CloudWatch in structured JSON format
            logger.info(measurement.to_json())
        
        # Calculate summary statistics
        successful_measurements = [m for m in measurements if m.success]
        success_rate = len(successful_measurements) / len(measurements) if measurements else 0
        
        summary = {
            'instance_id': instance_id,
            'vpc_id': vpc_id,
            'subnet_id': subnet_id,
            'private_ip': private_ip,
            'total_peers': len(peers),
            'successful_measurements': len(successful_measurements),
            'failed_measurements': len(measurements) - len(successful_measurements),
            'success_rate': round(success_rate * 100, 2),
            'measurements': [
                {
                    'target_instance_id': m.target_instance_id,
                    'target_ip': m.target_ip,
                    'success': m.success,
                    'rtt_ms': m.rtt_ms,
                    'error': m.error
                }
                for m in measurements
            ]
        }
        
        logger.info(f"Summary: {json.dumps(summary)}")
        
        return {
            'statusCode': 200,
            'body': json.dumps(summary)
        }
        
    finally:
        # Clean up socket
        sock.close()
        logger.info("UDP socket closed")
