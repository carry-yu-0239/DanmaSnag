"""Read verified APK v2/v3 signing block certs; require a single common signer."""
import hashlib
import pathlib
import struct
import sys

def lp(data, at=0):
    length=struct.unpack_from('<I',data,at)[0]
    end=at+4+length
    if end>len(data):
        raise ValueError('truncated length-prefixed field')
    return data[at+4:end],end

def digest(path):
    data=pathlib.Path(path).read_bytes()
    pos=data.rfind(b'PK\x05\x06')
    if pos<0:
        raise ValueError('ZIP end marker missing')
    central=struct.unpack_from('<I',data,pos+16)[0]
    size=struct.unpack_from('<Q',data,central-24)[0]
    if data[central-16:central]!=b'APK Sig Block 42':
        raise ValueError('APK signature block missing')
    start=central-size-8
    assert struct.unpack_from('<Q',data,start)[0]==size
    at=start+8; choices={}
    while at<central-24:
        n=struct.unpack_from('<Q',data,at)[0]
        assert n>=4 and at+8+n<=central-24
        ident=struct.unpack_from('<I',data,at+8)[0]
        choices[ident]=data[at+12:at+8+n]
        at+=8+n
    # Prefer currently used v2, then v3.
    value=choices.get(0x7109871a) or choices.get(0xf05368c0)
    if value is None:
        raise ValueError('APK v2/v3 signer missing')
    signers,_=lp(value)
    signer,end=lp(signers)
    assert end==len(signers),'multiple signers not expected'
    signed,_=lp(signer)
    _,offset=lp(signed)
    certs,_=lp(signed,offset)
    cert,_=lp(certs)
    return hashlib.sha256(cert).hexdigest()

certs=[]
for path in sys.argv[1:]:
    cert=digest(path)
    print(path,cert,flush=True)
    certs.append(cert)
if not certs or len(set(certs))!=1:
    raise SystemExit('Release and test signer mismatch')
print('All APKs have identical certificate SHA-256')
