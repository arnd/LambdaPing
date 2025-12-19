#!/bin/bash

# Query and analyze LambdaPing latency measurement results

echo "=========================================="
echo "LambdaPing Results Query Tool"
echo "=========================================="
echo ""

# Configuration
REGION="${AWS_REGION:-us-east-1}"
LOG_GROUP="${LOG_GROUP_NAME:-/aws/lambda/LambdaPing}"
TIME_RANGE="${TIME_RANGE:-30m}"

# Check if AWS CLI is installed
if ! command -v aws &> /dev/null; then
    echo "Error: AWS CLI is not installed"
    exit 1
fi

# Function to display usage
usage() {
    echo "Usage: $0 [OPTIONS]"
    echo ""
    echo "Options:"
    echo "  -l, --log-group NAME    CloudWatch log group name (default: /aws/lambda/LambdaPing)"
    echo "  -r, --region REGION     AWS region (default: us-east-1)"
    echo "  -t, --time RANGE        Time range to query (default: 30m)"
    echo "                          Examples: 5m, 1h, 2h, 1d"
    echo "  -s, --summary           Show summary statistics only"
    echo "  -f, --failed            Show only failed measurements"
    echo "  -h, --help              Display this help message"
    echo ""
    echo "Examples:"
    echo "  $0 -t 1h                       # Query last hour"
    echo "  $0 -s                          # Show summary only"
    echo "  $0 -f -t 2h                    # Show failures from last 2 hours"
    exit 0
}

# Parse command line arguments
SHOW_SUMMARY=false
SHOW_FAILED_ONLY=false

while [[ $# -gt 0 ]]; do
    case $1 in
        -l|--log-group)
            LOG_GROUP="$2"
            shift 2
            ;;
        -r|--region)
            REGION="$2"
            shift 2
            ;;
        -t|--time)
            TIME_RANGE="$2"
            shift 2
            ;;
        -s|--summary)
            SHOW_SUMMARY=true
            shift
            ;;
        -f|--failed)
            SHOW_FAILED_ONLY=true
            shift
            ;;
        -h|--help)
            usage
            ;;
        *)
            echo "Unknown option: $1"
            usage
            ;;
    esac
done

# Convert time range to milliseconds
case $TIME_RANGE in
    *m)
        MINUTES=${TIME_RANGE%m}
        START_TIME=$(($(date +%s) - MINUTES * 60))
        ;;
    *h)
        HOURS=${TIME_RANGE%h}
        START_TIME=$(($(date +%s) - HOURS * 3600))
        ;;
    *d)
        DAYS=${TIME_RANGE%d}
        START_TIME=$(($(date +%s) - DAYS * 86400))
        ;;
    *)
        echo "Invalid time range format: $TIME_RANGE"
        exit 1
        ;;
esac

START_TIME_MS=$((START_TIME * 1000))

echo "Querying logs from: $(date -d @$START_TIME)"
echo "Log Group: $LOG_GROUP"
echo "Region: $REGION"
echo ""

# CloudWatch Insights query
if [ "$SHOW_FAILED_ONLY" = true ]; then
    QUERY='fields @timestamp, source_instance_id, target_instance_id, target_ip, error
| filter measurement_type = "network_latency" and success = false
| sort @timestamp desc'
else
    QUERY='fields @timestamp, source_instance_id, target_instance_id, target_ip, success, rtt_ms, error
| filter measurement_type = "network_latency"
| sort @timestamp desc'
fi

echo "Starting CloudWatch Insights query..."
QUERY_ID=$(aws logs start-query \
    --log-group-name "$LOG_GROUP" \
    --start-time "$START_TIME_MS" \
    --end-time "$(date +%s)000" \
    --query-string "$QUERY" \
    --region "$REGION" \
    --output text)

if [ -z "$QUERY_ID" ]; then
    echo "Error: Failed to start query"
    exit 1
fi

echo "Query ID: $QUERY_ID"
echo "Waiting for results..."

# Wait for query to complete
while true; do
    STATUS=$(aws logs get-query-results \
        --query-id "$QUERY_ID" \
        --region "$REGION" \
        --query 'status' \
        --output text)
    
    if [ "$STATUS" = "Complete" ]; then
        break
    elif [ "$STATUS" = "Failed" ] || [ "$STATUS" = "Cancelled" ]; then
        echo "Query failed with status: $STATUS"
        exit 1
    fi
    
    sleep 2
done

# Get results
echo ""
echo "=========================================="
echo "Query Results"
echo "=========================================="
echo ""

aws logs get-query-results \
    --query-id "$QUERY_ID" \
    --region "$REGION" \
    --output table

# Calculate summary statistics if requested
if [ "$SHOW_SUMMARY" = true ] || [ "$SHOW_FAILED_ONLY" = false ]; then
    echo ""
    echo "=========================================="
    echo "Summary Statistics"
    echo "=========================================="
    echo ""
    
    # Query for summary
    SUMMARY_QUERY='fields @timestamp, success, rtt_ms
| filter measurement_type = "network_latency"
| stats count() as total,
        sum(success) as successful,
        count() - sum(success) as failed,
        avg(rtt_ms) as avg_latency,
        min(rtt_ms) as min_latency,
        max(rtt_ms) as max_latency,
        pct(rtt_ms, 50) as p50_latency,
        pct(rtt_ms, 95) as p95_latency,
        pct(rtt_ms, 99) as p99_latency'
    
    SUMMARY_QUERY_ID=$(aws logs start-query \
        --log-group-name "$LOG_GROUP" \
        --start-time "$START_TIME_MS" \
        --end-time "$(date +%s)000" \
        --query-string "$SUMMARY_QUERY" \
        --region "$REGION" \
        --output text)
    
    # Wait for summary query
    while true; do
        STATUS=$(aws logs get-query-results \
            --query-id "$SUMMARY_QUERY_ID" \
            --region "$REGION" \
            --query 'status' \
            --output text)
        
        if [ "$STATUS" = "Complete" ]; then
            break
        fi
        sleep 1
    done
    
    aws logs get-query-results \
        --query-id "$SUMMARY_QUERY_ID" \
        --region "$REGION" \
        --output table
fi

echo ""
echo "Query complete!"
