"""Prepare an arm request or decode exported UART. Never opens a device."""
import argparse
from dataclasses import asdict
import json
from pathlib import Path
from capture_protocol import Command,session_number
from capture_client import load_transcript,reply_view

def prepare_arm(session,test_id,arm_timeout,response_timeout,mask,reference,delay,width):
    c=Command('A',session_number(session),test_id,arm_timeout,response_timeout,mask,reference,delay,width)
    return dict(hardware_accessed=False,command=asdict(c),wire_ascii=c.wire.decode('ascii'),wire_hex=c.wire.hex())

def decode_transcript(path):
    return dict(hardware_accessed=False,source=str(Path(path).resolve()),
                ownership_verified=False,
                replies=[dict(opcode=r.opcode,code=r.code,raw_hex=raw.hex(),snapshot=reply_view(r)) for raw,r in load_transcript(path)])

def main():
    p=argparse.ArgumentParser(description=__doc__)
    sub=p.add_subparsers(dest='action',required=True)
    a=sub.add_parser('arm');a.add_argument('--session',required=True);a.add_argument('--id',type=int,required=True)
    a.add_argument('--arm-timeout',type=int,required=True);a.add_argument('--response-timeout',type=int,required=True)
    a.add_argument('--mask',type=int,choices=[1,2,3],required=True);a.add_argument('--reference',type=int,choices=[0,1],required=True)
    a.add_argument('--delay',type=int,default=0);a.add_argument('--width',type=int,default=0)
    d=sub.add_parser('decode');d.add_argument('path')
    args=p.parse_args()
    result=prepare_arm(args.session,args.id,args.arm_timeout,args.response_timeout,args.mask,args.reference,args.delay,args.width) if args.action=='arm' else decode_transcript(args.path)
    print(json.dumps(result,ensure_ascii=False,indent=2))

if __name__=='__main__':main()
